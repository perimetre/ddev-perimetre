#!/usr/bin/env bash
#ddev-generated
# Perimetre pull, host side. Called by .ddev/providers/<env>.yaml and `ddev pull-uploads`, from the
# project root. Settings, SSH user and server access come from common.sh.
#
# Nothing here starts WordPress on the server: only WP-CLI commands that stop at wp-config.php
# (db, config, core version). Loading WordPress there would run the site's plugins, and an object
# cache plugin can flush production's cache (seen with Object Cache Pro on stelpro.com).
#
#   pull.sh db <env>       stream a database export to .ddev/.downloads/db.sql.gz
#   pull.sh code <env>     copy the plugins git doesn't track; install missing parent themes
#   pull.sh uploads <env>  copy the uploads (media)

set -eu -o pipefail

step="${1:?usage: pull.sh db|code|uploads <env>}"
env="${2:?usage: pull.sh db|code|uploads <env>}"

# shellcheck source=common.sh
. .ddev/perimetre/common.sh

case "${step}" in
  db)
    mkdir -p "${downloads}"
    # What the import needs: the URL to replace, the WordPress version (for when core is missing) and
    # the table prefix (checked against the local one before anything local is replaced).
    read_site_info
    # Checked here, before the export and the snapshot, when the local wp-config.php can be read; without
    # it yet, the import checks it once core is downloaded. `wp config get`, not `wp db prefix`: the
    # latter starts WordPress and fails on an empty local database.
    local_prefix="$(ddev exec --raw -- wp config get table_prefix 2>/dev/null || true)"
    if [ -n "${local_prefix}" ] && [ "${local_prefix}" != "${table_prefix}" ]; then
      die "${env} uses the table prefix '${table_prefix}', your wp-config.php reads '${local_prefix}'. Set the local prefix to '${table_prefix}' (\$table_prefix in wp-config.php, or DB_PREFIX if the site's config reads it) and pull again. Nothing was changed."
    fi
    echo "Exporting the ${env} database as ${target}..."
    export_db "${downloads}/db.sql.gz"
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
    {
      printf 'SOURCE_ENV=%q\n' "${env}"
      printf 'SOURCE_SITEURL=%q\n' "${siteurl}"
      printf 'SOURCE_WP_VERSION=%q\n' "${wp_version}"
      printf 'SOURCE_TABLE_PREFIX=%q\n' "${table_prefix}"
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
    # Plugins git tracks are ours: never touched. Every other plugin the server has becomes an exact
    # copy of the server's, so files a plugin update removed don't linger here and clash with the new
    # version (a leftover WPForms file fataled oiq-sitecorpo). Folders that exist only here (an
    # untracked plugin someone is writing) are left alone.
    # Excluded paths are never deleted by --delete; excludes are used rather than a protect filter
    # because macOS's rsync (openrsync) protects a folder's whole contents with one.
    # Themes aren't copied: we work in tracked themes, and the others are WordPress's defaults or parent
    # themes that come from wordpress.org or a plugin. Only a missing parent is installed (below).
    on_server="$(remote "cd ${qpath}/wp-content && [ -d plugins ] && ls -A1 plugins; true")" \
      || die "couldn't list the plugins on ${env}: ${hint}"
    [ -n "${on_server}" ] || die "no plugins found on ${env} in ${path}/wp-content/plugins."
    local_dir="${wp_content}/plugins"
    mkdir -p "${local_dir}"
    excludes=()
    local_only=()
    tracked="$(tracked_plugins)"
    while IFS= read -r name; do
      [ -n "${name}" ] && excludes+=("--exclude=/$(rsync_escape "${name}")")
    done <<< "${tracked}"
    while IFS= read -r name; do
      [ -n "${name}" ] || continue
      grep -qxF "${name}" <<< "${tracked}" && continue
      if ! grep -qxF "${name}" <<< "${on_server}"; then
        excludes+=("--exclude=/$(rsync_escape "${name}")")
        local_only+=("${name}")
      fi
    done < <(ls -A1 "${local_dir}")
    echo "Copying plugins from ${env} ($(printf '%s\n' "${tracked}" | grep -c . || true) tracked by git and ${#local_only[@]} only here, skipped)..."
    changes="$(copy -i --delete ${excludes[@]+"${excludes[@]}"} "${target}:${path}/wp-content/plugins/" "${local_dir}/")" \
      || die "copying plugins from ${env} failed: ${hint}"
    deleted="$(printf '%s\n' "${changes}" | grep '^\*deleting' | sed -E 's/^\*deleting +//' || true)"
    if [ -n "${deleted}" ]; then
      echo "  Deleted $(printf '%s\n' "${deleted}" | wc -l | tr -d ' ') local files and folders that ${env} doesn't have, for example:"
      printf '%s\n' "${deleted}" | sed -n '1,10s#^#    plugins/#p'
    fi

    # A tracked child theme needs its parent (Template: in its style.css). If the parent is missing here,
    # install it from wordpress.org at the server's version. The local guard lets WordPress reach it.
    themes_dir="${wp_content}/themes"
    while IFS= read -r child; do
      [ -n "${child}" ] && [ -f "${themes_dir}/${child}/style.css" ] || continue
      parent="$(header_field Template "${themes_dir}/${child}/style.css")"
      [ -n "${parent}" ] && [ ! -d "${themes_dir}/${parent}" ] || continue
      version="$(remote "f=${qpath}/wp-content/themes/$(printf '%q' "${parent}")/style.css; [ -f \"\${f}\" ] && cat \"\${f}\"; true" | header_field Version -)" || version=""
      if [ -z "${version}" ]; then
        echo "  The theme ${child} needs its parent theme ${parent}, which isn't here or on ${env}. Install it by hand."
        continue
      fi
      echo "Installing ${parent} ${version} from wordpress.org (the parent theme of ${child})..."
      if ! ddev exec --raw -- wp theme install "${parent}" --version="${version}" --skip-plugins --skip-themes --quiet; then
        echo "  Couldn't install ${parent} ${version} from wordpress.org: it may be a premium theme a plugin installs. ${child} won't work until it's here."
      fi
    done < <(git ls-files -- "${themes_dir}" | sed "s#^${themes_dir}/##" | cut -d/ -f1 | sort -u)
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
