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

[ -f "${config}" ] || die "${config} is missing. The wp-project-setup skill writes it; see the add-on README."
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

[ -n "${project}" ] || die "'project' is not set in ${config}."
[ -n "${host}" ] && [ -n "${path}" ] || die "no '${env}' environment (host and path) in ${config}."

# SSH username: <user part of the developer's git email>-<project>-<env>.
# Overridden by PERIMETRE_SSH_USER in the shell, or by the environment's user in local.yaml.
if [ -n "${PERIMETRE_SSH_USER:-}" ]; then
  user="${PERIMETRE_SSH_USER}"
elif [ -n "${env_user}" ]; then
  user="${env_user}"
else
  email="$(git config user.email || true)"
  [ -n "${email}" ] || die "no git email configured (git config user.email); or set PERIMETRE_SSH_USER."
  user="$(printf '%s' "${email%%@*}" | tr '[:upper:]' '[:lower:]')-${project}-${env}"
fi
target="${user}@${host}"

ssh_opts=(-o ConnectTimeout=15)
# shellcheck disable=SC2029 # the command is built locally on purpose
remote() { ssh "${ssh_opts[@]}" "${target}" "$@"; }
qpath="$(printf '%q' "${path}")"
copy() { rsync -az -e "ssh ${ssh_opts[*]}" "$@"; }
hint="check that ${user} exists on the ${env} app with your SSH key, and the path in ${config} (or your .ddev/perimetre/local.yaml)."

case "${step}" in
  db)
    mkdir -p "${downloads}"
    echo "Exporting the ${env} database as ${target}..."
    remote "cd ${qpath} && set -o pipefail && wp db export - --single-transaction --quick --lock-tables=false | gzip -c" \
      > "${downloads}/db.sql.gz" || die "the export failed: ${hint}"
    gzip -t "${downloads}/db.sql.gz" || die "the database export is incomplete."
    # What the import needs: the URL to replace, and the WordPress version, for when core is missing.
    # The site URL is read from the database; WP_SITEURL in wp-config.php wins if it's set.
    siteurl="$(remote "cd ${qpath} && wp config get WP_SITEURL 2>/dev/null || wp db query \"SELECT option_value FROM \$(wp config get table_prefix)options WHERE option_name = 'siteurl'\" --skip-column-names")"
    [ -n "${siteurl}" ] || die "couldn't read the site URL from the ${env} database."
    {
      printf 'SOURCE_ENV=%q\n' "${env}"
      printf 'SOURCE_SITEURL=%q\n' "${siteurl}"
      printf 'SOURCE_WP_VERSION=%q\n' "$(remote "cd ${qpath} && wp core version")"
    } > "${downloads}/source.env"
    # Missing uploads now come from the environment just pulled, or its media_url (for example staging
    # pointing to prod when staging doesn't keep every file). A developer's .ddev/perimetre/local.yaml
    # can override that.
    mkdir -p "${state}"
    printf '%s\n' "${media_url:-${siteurl}}" > "${state}/media-source"
    ddev mutagen sync >/dev/null 2>&1 || true   # with Mutagen, the container sees the file only after a sync
    ddev exec --raw -- bash /var/www/html/.ddev/perimetre/media.sh --reload
    ;;

  code)
    # Plugins and themes git tracks are ours: never overwritten. Everything else comes from the server.
    # Nothing local is deleted, so an untracked plugin someone is working on survives.
    for kind in plugins themes; do
      local_dir="${wp_content}/${kind}"
      mkdir -p "${local_dir}"
      excludes=()
      while IFS= read -r name; do
        [ -n "${name}" ] && excludes+=("--exclude=/${name}")
      done < <(git ls-files -- "${local_dir}" | sed "s#^${local_dir}/##" | cut -d/ -f1 | sort -u)
      echo "Copying ${kind} from ${env} (${#excludes[@]} tracked by git, skipped)..."
      copy ${excludes[@]+"${excludes[@]}"} "${target}:${path}/wp-content/${kind}/" "${local_dir}/"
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
