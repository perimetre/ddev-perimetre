#!/usr/bin/env bash
#ddev-generated
# Perimetre pull, host side. Called by .ddev/providers/<env>.yaml and `ddev pull-uploads`, from the
# project root. Runs on the developer's machine so it uses their own SSH key and git email:
# nothing about the developer is stored in the project.
#
# Nothing here starts WordPress on the server: only WP-CLI commands that stop at wp-config.php
# (db, config, core version). Loading WordPress there would run the site's plugins, and an object
# cache plugin can flush production's cache (seen with Object Cache Pro on stelpro.com).
#
#   pull.sh db <env>       stream a database export to .ddev/.downloads/db.sql.gz
#   pull.sh code <env>     copy the plugins and themes git doesn't track
#   pull.sh uploads <env>  copy the uploads (media)

set -eu -o pipefail

step="${1:?usage: pull.sh db|code|uploads <env>}"
env="${2:?usage: pull.sh db|code|uploads <env>}"

config=".ddev/perimetre.yaml"
downloads=".ddev/.downloads"
state=".ddev/perimetre/state"   # this machine only, ignored by git

die() { printf 'perimetre: %s\n' "$*" >&2; exit 1; }

[ -f "${config}" ] || die "${config} is missing. A site adds it, with its environments, once it has a server to pull from; see the add-on README."
ddev mutagen sync >/dev/null 2>&1 || true   # with Mutagen, the container must see the latest settings files

# Settings: the site's .ddev/perimetre.yaml, with the developer's own .ddev/perimetre/local.yaml (ignored
# by git) merged over it, so a developer can point an environment at another host, path or user.
# Read with the yq inside the web container, so the host needs nothing extra.
cfg() {
  # shellcheck disable=SC2016 # $i is yq's, not the shell's
  ddev exec --raw -- bash -c 'cd /var/www/html/.ddev && { if [ -f perimetre/local.yaml ]; then yq ea ". as \$i ireduce ({}; . * \$i)" perimetre.yaml perimetre/local.yaml; else cat perimetre.yaml; fi; } | yq -r "$1 // \"\""' _ "$1" 2>/dev/null
}

project="$(cfg '.project')"
host="$(cfg ".environments.${env}.host")"
path="$(cfg ".environments.${env}.path")"
media_url="$(cfg ".environments.${env}.media_url")"
env_user="$(cfg ".environments.${env}.user")"
docroot="$(ddev exec --raw -- yq -r '.docroot // ""' /var/www/html/.ddev/config.yaml 2>/dev/null)"
wp_content="${docroot:+${docroot}/}wp-content"

[ -n "${host}" ] && [ -n "${path}" ] || die "no '${env}' environment (host and path) in ${config}. A site lists each environment once its server exists."

# SSH username: the environment's user, if set. That's in the site's file when everyone shares it
# (WP Engine: the environment name), or in a developer's local.yaml when it's theirs.
# Otherwise (Cloudways): <user part of the developer's git email>-<project>-<env>.
if [ -n "${env_user}" ]; then
  user="${env_user}"
else
  [ -n "${project}" ] || die "'project' is not set in ${config} (needed to build your SSH username), and '${env}' has no user."
  email="$(git config user.email || true)"
  [ -n "${email}" ] || die "no git email configured (git config user.email); or set the environment's user in .ddev/perimetre/local.yaml."
  user="$(printf '%s' "${email%%@*}" | tr '[:upper:]' '[:lower:]')-${project}-${env}"
fi
target="${user}@${host}"

ssh_opts=(-o ConnectTimeout=15)
# The command goes to the server's bash on stdin, not as SSH arguments: WP Engine's SSH gateway parses
# arguments one extra time, which strips quotes and backslashes. Keep each command on one line, so bash
# has read all of it before anything in it can read stdin.
remote() { printf '%s\n' "$1" | ssh "${ssh_opts[@]}" "${target}" 'bash -s'; }
qpath="$(printf '%q' "${path}")"
copy() { rsync -az -e "ssh ${ssh_opts[*]}" "$@"; }
hint="check that you can SSH to ${target} with your key (Cloudways: your app user on the ${env} app; WP Engine: your portal user's access to the environment and your key in your profile), and the path in ${config} (or your .ddev/perimetre/local.yaml)."

case "${step}" in
  db)
    mkdir -p "${downloads}"
    echo "Exporting the ${env} database as ${target}..."
    remote "cd ${qpath} && set -o pipefail && wp db export - --single-transaction --quick --lock-tables=false | gzip -c" \
      > "${downloads}/db.sql.gz" || die "the export failed: ${hint}"
    gzip -t "${downloads}/db.sql.gz" || die "the database export is incomplete."
    # The import replaces the whole local database. Keep a snapshot of it first, unless it's empty.
    local_tables="$(ddev exec --raw -- mysql -N -e 'SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE()' 2>/dev/null || echo unknown)"
    if [ "${local_tables}" != "0" ]; then
      snapshot="perimetre-before-pull-${env}-$(date +%Y%m%d-%H%M%S)"
      echo "Saving your local database as snapshot ${snapshot}..."
      ddev snapshot --name "${snapshot}" >/dev/null || die "couldn't snapshot the local database, so nothing was imported."
      count="$(ddev snapshot --list 2>/dev/null | grep -c 'perimetre-before-pull-' || true)"
      echo "  Restore it:   ddev snapshot restore ${snapshot}"
      echo "  Delete it:    ddev snapshot --cleanup --name ${snapshot} -y"
      echo "  ${count} snapshot(s) from pulls so far, in .ddev/db_snapshots (not committed). List them: ddev snapshot --list"
    fi
    # What the import needs: the URL to replace, and the WordPress version, for when core is missing.
    # The site URL is read from the database; WP_SITEURL in wp-config.php wins if it's set.
    # One connection for both (WP Engine allows 5 per user): the URL on the first line, the version on the second.
    info="$(remote "cd ${qpath} && { wp config get WP_SITEURL 2>/dev/null || wp db query \"SELECT option_value FROM \$(wp config get table_prefix)options WHERE option_name = 'siteurl'\" --skip-column-names; } && wp core version")" \
      || die "couldn't read the site URL and WordPress version on ${env}: ${hint}"
    info="$(printf '%s\n' "${info}" | sed '/^[[:space:]]*$/d')"   # the database query adds an empty line
    siteurl="$(printf '%s\n' "${info}" | sed -n 1p)"
    wp_version="$(printf '%s\n' "${info}" | sed -n 2p)"
    [ -n "${siteurl}" ] || die "couldn't read the site URL from the ${env} database."
    [ -n "${wp_version}" ] || die "couldn't read the WordPress version on ${env}."
    {
      printf 'SOURCE_ENV=%q\n' "${env}"
      printf 'SOURCE_SITEURL=%q\n' "${siteurl}"
      printf 'SOURCE_WP_VERSION=%q\n' "${wp_version}"
    } > "${downloads}/source.env"
    # Missing uploads now come from the environment just pulled, or its media_url (for example staging
    # pointing to prod when staging doesn't keep every file). A developer's .ddev/perimetre/local.yaml
    # can override that. The environment's name is kept too, for its media_auth (a password-protected
    # environment's credentials, in local.yaml).
    mkdir -p "${state}"
    printf '%s\n' "${media_url:-${siteurl}}" > "${state}/media-source"
    printf '%s\n' "${env}" > "${state}/media-env"
    ddev mutagen sync >/dev/null 2>&1 || true   # with Mutagen, the container sees the file only after a sync
    ddev exec --raw -- bash /var/www/html/.ddev/perimetre/media.sh --reload
    ;;

  code)
    # Plugins and themes git tracks are ours: never touched. Every other plugin or theme the server has
    # becomes an exact copy of the server's, so files a plugin update removed don't linger here and
    # clash with the new version (a leftover WPForms file fataled oiq-sitecorpo). Folders that exist only
    # here (an untracked plugin someone is writing) are left alone.
    # Excluded paths are never deleted by --delete; excludes are used rather than a protect filter
    # because macOS's rsync (openrsync) protects a folder's whole contents with one.
    on_server="$(remote "cd ${qpath}/wp-content && for k in plugins themes; do [ -d \"\${k}\" ] && ls -A1 \"\${k}\" | sed \"s#^#\${k}/#\"; done; true")" \
      || die "couldn't list the plugins and themes on ${env}: ${hint}"
    [ -n "${on_server}" ] || die "no plugins or themes found on ${env} in ${path}/wp-content."
    rsync_escape() { printf '%s' "$1" | sed 's/[][*?\\]/\\&/g'; }
    for kind in plugins themes; do
      local_dir="${wp_content}/${kind}"
      mkdir -p "${local_dir}"
      excludes=()
      local_only=()
      tracked="$(git ls-files -- "${local_dir}" | sed "s#^${local_dir}/##" | cut -d/ -f1 | sort -u)"
      while IFS= read -r name; do
        [ -n "${name}" ] && excludes+=("--exclude=/$(rsync_escape "${name}")")
      done <<< "${tracked}"
      while IFS= read -r name; do
        [ -n "${name}" ] || continue
        grep -qxF "${name}" <<< "${tracked}" && continue
        if ! grep -qxF "${kind}/${name}" <<< "${on_server}"; then
          excludes+=("--exclude=/$(rsync_escape "${name}")")
          local_only+=("${name}")
        fi
      done < <(ls -A1 "${local_dir}")
      echo "Copying ${kind} from ${env} ($(printf '%s\n' "${tracked}" | grep -c . || true) tracked by git and ${#local_only[@]} only here, skipped)..."
      changes="$(copy -i --delete ${excludes[@]+"${excludes[@]}"} "${target}:${path}/wp-content/${kind}/" "${local_dir}/")" \
        || die "copying ${kind} from ${env} failed: ${hint}"
      deleted="$(printf '%s\n' "${changes}" | grep '^\*deleting' | sed -E 's/^\*deleting +//' || true)"
      if [ -n "${deleted}" ]; then
        echo "  Deleted $(printf '%s\n' "${deleted}" | wc -l | tr -d ' ') local files and folders that ${env} doesn't have, for example:"
        printf '%s\n' "${deleted}" | sed -n "1,10s#^#    ${kind}/#p"
      fi
    done
    ;;

  uploads)
    # Everything in the uploads folder. Nothing local is deleted.
    mkdir -p "${wp_content}/uploads"
    size="$(remote "du -sh ${qpath}/wp-content/uploads | cut -f1")" || die "can't read the uploads: ${hint}"
    echo "Copying uploads from ${env} as ${target} (${size})..."
    copy "${target}:${path}/wp-content/uploads/" "${wp_content}/uploads/"
    ;;

  *)
    die "unknown step '${step}'."
    ;;
esac
