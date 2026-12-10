#!/usr/bin/env bash
#ddev-generated
# Perimetre, host side: what pull.sh and backup.sh share. Sourced, from the project root, with ${env}
# set. Resolves the environment's settings and the developer's SSH user, and defines how to reach the
# server. Runs on the developer's machine so it uses their own SSH key and git email: nothing about
# the developer is stored in the project.
# shellcheck disable=SC2034,SC2154 # sourced: the caller sets env and uses the variables set here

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
host="$(cfg ".environments.\"${env}\".host")"
path="$(cfg ".environments.\"${env}\".path")"
media_url="$(cfg ".environments.\"${env}\".media_url")"
env_user="$(cfg ".environments.\"${env}\".user")"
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

# The site URL (WP_SITEURL in wp-config.php wins over the database), the WordPress version and the
# table prefix, one per line, in one connection (WP Engine allows 5 per user). Nothing here starts
# WordPress: `wp config get` only parses wp-config.php, and `db query` and `core version` stop there.
# Not every db command does: `wp db prefix` starts WordPress far enough to load the object cache, and
# flushed stelpro.com's Object Cache Pro when it was used here (2026-12-10). Read the prefix with
# `wp config get table_prefix`.
read_site_info() {
  local info
  info="$(remote "cd ${qpath} && { wp config get WP_SITEURL 2>/dev/null || wp db query \"SELECT option_value FROM \$(wp config get table_prefix)options WHERE option_name = 'siteurl'\" --skip-column-names; } && wp core version && wp config get table_prefix")" \
    || die "couldn't read the site URL, WordPress version and table prefix on ${env}: ${hint}"
  info="$(printf '%s\n' "${info}" | sed '/^[[:space:]]*$/d')"   # the database query adds an empty line
  siteurl="$(printf '%s\n' "${info}" | sed -n 1p)"
  wp_version="$(printf '%s\n' "${info}" | sed -n 2p)"
  table_prefix="$(printf '%s\n' "${info}" | sed -n 3p)"
  [ -n "${siteurl}" ] || die "couldn't read the site URL from the ${env} database."
  [ -n "${wp_version}" ] || die "couldn't read the WordPress version on ${env}."
  [ -n "${table_prefix}" ] || die "couldn't read the table prefix on ${env}."
}

# Stream a database export into a file, and check it's complete.
export_db() {
  remote "cd ${qpath} && set -o pipefail && wp db export - --single-transaction --quick --lock-tables=false | gzip -c" \
    > "$1" || die "the export failed: ${hint}"
  gzip -t "$1" || die "the database export is incomplete."
}

# Plugins git tracks (one name per line): the deploy owns them, so pulls, backups and pushes skip them.
tracked_plugins() { git ls-files -- "${wp_content}/plugins" | sed "s#^${wp_content}/plugins/##" | cut -d/ -f1 | sort -u; }
rsync_escape() { printf '%s' "$1" | sed 's/[][*?\\]/\\&/g'; }

# A field of a theme's style.css header ("Template", "Version"), from a file or "-" for stdin.
# Headers are often inside a comment, so a leading " * " is allowed.
header_field() {
  sed -n "s/^[[:space:]*]*$1:[[:space:]]*//p" "$2" | sed -n 1p | tr -d '\r' | sed 's/[[:space:]]*$//'
}
