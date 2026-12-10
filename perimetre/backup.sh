#!/usr/bin/env bash
#ddev-generated
# Perimetre backup, host side. Called by `ddev backup`, from the project root. Downloads what a server
# has into .ddev/perimetre/backups/<env>-<date>-<time>/ (ignored by git). Nothing local changes, and
# nothing starts WordPress on the server: the same read-only commands as the pull.
#
#   backup.sh <env> [db] [code] [uploads]    no part named: db and code
#
# The folder:
#   db.sql.gz                 the database
#   wp-content/plugins/...    the plugins git doesn't track (code)
#   wp-content/uploads/...    the uploads (uploads)
#   backup.env                where it came from: environment, URL, WordPress version, table prefix

set -eu -o pipefail

env="${1:?usage: backup.sh <env> [db] [code] [uploads]}"
shift
parts=("$@")
[ "${#parts[@]}" -gt 0 ] || parts=(db code)
for part in "${parts[@]}"; do
  case "${part}" in db|code|uploads) ;; *) printf 'perimetre: unknown part %s: db, code or uploads.\n' "${part}" >&2; exit 1 ;; esac
done
want() { printf '%s\n' "${parts[@]}" | grep -qxF "$1"; }

# shellcheck source=common.sh
. .ddev/perimetre/common.sh

read_site_info
folder=".ddev/perimetre/backups/${env}-$(date +%Y%m%d-%H%M%S)"
mkdir -p "${folder}"
# A failed backup leaves nothing that looks like one.
done_ok=""
trap '[ -n "${done_ok}" ] || { rm -rf "${folder}"; echo "perimetre: the backup failed; nothing was kept." >&2; }' EXIT

{
  printf 'BACKUP_ENV=%q\n' "${env}"
  printf 'BACKUP_SITEURL=%q\n' "${siteurl}"
  printf 'BACKUP_WP_VERSION=%q\n' "${wp_version}"
  printf 'BACKUP_TABLE_PREFIX=%q\n' "${table_prefix}"
  printf 'BACKUP_PARTS=%q\n' "${parts[*]}"
} > "${folder}/backup.env"

if want db; then
  echo "Backing up the ${env} database as ${target}..."
  export_db "${folder}/db.sql.gz"
fi

if want code; then
  # The plugins git doesn't track: the ones a push or a server update replaces. Tracked plugins are in git.
  excludes=()
  while IFS= read -r name; do
    [ -n "${name}" ] && excludes+=("--exclude=/$(rsync_escape "${name}")")
  done < <(tracked_plugins)
  echo "Backing up the plugins git doesn't track..."
  mkdir -p "${folder}/wp-content/plugins"
  copy ${excludes[@]+"${excludes[@]}"} "${target}:${path}/wp-content/plugins/" "${folder}/wp-content/plugins/" \
    || die "copying the plugins from ${env} failed: ${hint}"
fi

if want uploads; then
  size="$(remote "du -sh ${qpath}/wp-content/uploads | cut -f1")" || die "can't read the uploads: ${hint}"
  echo "Backing up the uploads (${size})..."
  mkdir -p "${folder}/wp-content/uploads"
  copy "${target}:${path}/wp-content/uploads/" "${folder}/wp-content/uploads/" \
    || die "copying the uploads from ${env} failed: ${hint}"
fi

done_ok=1
count="$(find .ddev/perimetre/backups -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')"
echo
echo "Backed up ${env} (${parts[*]}) to ${folder} ($(du -sh "${folder}" | cut -f1))."
echo "  ${count} backup(s) in .ddev/perimetre/backups (not committed). Delete one by deleting its folder."
