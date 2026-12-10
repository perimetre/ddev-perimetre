#!/usr/bin/env bash
#ddev-generated
# Perimetre push, host side. Called by `ddev push-to`, from the project root. The pull in reverse: copies
# the local site to a server and overwrites it. Meant for servers that aren't live yet (setting one up,
# the pushes before launch). Asks first, and offers a backup (ddev backup).
#
#   push.sh <env> [db] [code] [uploads] [--dry-run]     no part named: all three
#
#   db       the local database replaces the server's (tables only on the server are kept). Then, on the
#            server: the local host replaced by the server's, accounts a pull scrubbed locked, caches flushed.
#   code     each plugin git doesn't track becomes an exact copy of the local one. Plugins git tracks (the
#            deploy's), plugins only on the server, mu-plugins and themes aren't touched.
#   uploads  copied up; nothing on the server is deleted.
#
# Unlike the pull, this starts WordPress on the server (search-replace, cache flush): it's changing
# everything there anyway.

set -eu -o pipefail

# The answers to the questions come from the real stdin, kept on fd 3. Every other command gets an empty
# one: ddev exec and ssh would otherwise swallow what's waiting there (piped answers, keys typed ahead).
exec 3<&0 </dev/null

die() { printf 'perimetre: %s\n' "$*" >&2; exit 1; }
usage="usage: ddev push-to prod|staging|dev [db] [code] [uploads] [--dry-run]"

env=""
parts=()
dry_run=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dry-run) dry_run=1 ;;
    db|code|uploads) parts+=("$1") ;;
    -*) die "unknown option $1. ${usage}" ;;
    *) [ -z "${env}" ] || die "unexpected '$1'. ${usage}"; env="$1" ;;
  esac
  shift
done
[ -n "${env}" ] || die "${usage}"
[ "${#parts[@]}" -gt 0 ] || parts=(db code uploads)
want() { printf '%s\n' "${parts[@]}" | grep -qxF "$1"; }

# shellcheck source=common.sh
. .ddev/perimetre/common.sh

read_site_info   # the server's URL, WordPress version and table prefix
host_of() { printf '%s' "$1" | sed -E 's#^[a-z]+://##; s#/.*$##'; }
local_url="$(ddev exec --raw -- printenv DDEV_PRIMARY_URL)"
local_host="$(host_of "${local_url}")"
server_host="$(host_of "${siteurl}")"

if want db; then
  # The pushed tables keep the local prefix: the server's wp-config.php must read the same one.
  local_prefix="$(ddev exec --raw -- wp db prefix --skip-plugins --skip-themes 2>/dev/null || true)"
  [ -n "${local_prefix}" ] || die "couldn't read the local table prefix."
  [ "${local_prefix}" = "${table_prefix}" ] || die "${env} uses the table prefix '${table_prefix}', your wp-config.php reads '${local_prefix}'. WordPress on ${env} wouldn't see the pushed tables. Make them the same (\$table_prefix in wp-config.php, here or on ${env}) and push again. Nothing was changed."
fi

echo "Push your local site (${local_url}) to ${env} (${siteurl}), as ${target}:"
want db && echo "  db: replaces ${env}'s database (tables only there are kept), //${local_host} becomes //${server_host}, accounts scrubbed by a pull (@example.test) are locked."
want code && echo "  code: each plugin git doesn't track becomes an exact copy of yours on ${env}. Tracked plugins and plugins only on ${env} aren't touched."
want uploads && echo "  uploads: copied up, nothing on ${env} deleted."
if [ -n "${dry_run}" ]; then
  echo "Dry run: nothing was written to ${env}."
  exit 0
fi

ask() { local answer=""; printf '%s' "$1" >&2; IFS= read -r answer <&3 || true; printf '%s' "${answer}"; }
backup=""
case "$(ask "Back up ${env}'s database and plugins first (ddev backup ${env})? [Y/n] ")" in n|N|no) ;; *) backup=1 ;; esac
[ "$(ask "Content on ${env} will be OVERWRITTEN and LOST. Type ${env} to confirm: ")" = "${env}" ] \
  || die "not confirmed. Nothing was changed on ${env}."

if [ -n "${backup}" ]; then
  bash .ddev/perimetre/backup.sh "${env}" || die "the backup failed, so nothing was pushed."
fi

if want db; then
  # Exported to a file and checked first, so a failed export can't be half-imported on the server.
  dump="${downloads}/push.sql.gz"
  echo "Exporting your local database..."
  ddev export-db --gzip --file="${dump}" >/dev/null || die "couldn't export the local database."
  gzip -t "${dump}" || die "the local export is incomplete."
  echo "Importing it on ${env}..."
  # The command goes first on bash's stdin, the dump right after it: bash reads its one line, and the
  # import reads the rest.
  { printf '%s\n' "cd ${qpath} && gzip -dc | wp db import - --quiet"; cat "${dump}"; } \
    | ssh "${ssh_opts[@]}" "${target}" 'bash -s' || die "the import on ${env} failed: ${hint}"
  rm -f "${dump}"
  # Only the host WordPress runs on is replaced, as the pull does the other way: on a headless site the
  # home URL is the frontend's. A pull's scrubbed accounts have the password "password": a site that
  # isn't live is often still public, so each gets an unusable one (a password reset gets people back in).
  echo "Replacing //${local_host} with //${server_host} on ${env}, locking scrubbed accounts, flushing the cache..."
  locked="$(remote "cd ${qpath} && wp search-replace $(printf '%q' "//${local_host}") $(printf '%q' "//${server_host}") --all-tables --skip-columns=guid --skip-plugins --skip-themes --quiet && wp db query \"UPDATE ${table_prefix}users SET user_pass = CONCAT('!locked:', SHA2(CONCAT(RAND(), ID), 256)), user_activation_key = '' WHERE user_email LIKE '%@example.test'; SELECT ROW_COUNT();\" --skip-column-names && wp cache flush --quiet")" \
    || die "the database is on ${env}, but replacing the URL, locking accounts or flushing the cache failed: ${hint}"
  # WP-CLI prints the count, then a "Success:" line.
  locked="$(printf '%s\n' "${locked}" | grep -E '^[[:space:]]*[0-9]+[[:space:]]*$' | tail -n 1 | tr -d '[:space:]' || true)"
fi

if want code; then
  # The pull's plugin step in reverse. Tracked plugins and plugins only on the server are excluded, so
  # --delete can't touch them.
  plugins_dir="${wp_content}/plugins"
  on_server="$(remote "cd ${qpath}/wp-content && [ -d plugins ] && ls -A1 plugins; true")" \
    || die "couldn't list the plugins on ${env}: ${hint}"
  excludes=()
  while IFS= read -r name; do
    [ -n "${name}" ] && excludes+=("--exclude=/$(rsync_escape "${name}")")
  done < <(tracked_plugins)
  while IFS= read -r name; do
    [ -n "${name}" ] && [ ! -e "${plugins_dir}/${name}" ] && excludes+=("--exclude=/$(rsync_escape "${name}")")
  done <<< "${on_server}"
  echo "Copying plugins to ${env}..."
  changes="$(copy -i --delete ${excludes[@]+"${excludes[@]}"} "${plugins_dir}/" "${target}:${path}/wp-content/plugins/")" \
    || die "copying plugins to ${env} failed: ${hint}"
  deleted="$(printf '%s\n' "${changes}" | grep -c '^\*deleting' || true)"
  [ "${deleted}" = "0" ] || echo "  Deleted ${deleted} files and folders on ${env} that your plugins don't have."
fi

if want uploads; then
  echo "Copying uploads to ${env}..."
  copy "${wp_content}/uploads/" "${target}:${path}/wp-content/uploads/" || die "copying uploads to ${env} failed: ${hint}"
fi

echo
echo "Done: ${parts[*]} pushed to ${env}."
if want db; then
  [ "${locked:-0}" = "0" ] || echo "  ${locked} scrubbed account(s) locked on ${env}: get in with a password reset."
  echo "  Perimetre Core's webhooks keep their local setting (off after a pull): set them for ${env} in Settings → Perimetre Core."
  echo "  If ${env} has a page cache (Varnish, CDN), purge it from the host's dashboard."
fi
