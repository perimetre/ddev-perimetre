#!/usr/bin/env bash
#ddev-generated
# Perimetre pull, web container side. Called by .ddev/providers/<env>.yaml after the download.
# Imports the database, scrubs it, points it at the local site, then runs the site's own hook.
# If anything fails after the import, the imported tables are dropped: a pulled database is never
# left unscrubbed.

set -eu -o pipefail

root=/var/www/html
wp_root="${root}/${DDEV_DOCROOT:-}"
downloads="${root}/.ddev/.downloads"
config="${root}/.ddev/perimetre.yaml"
hook="${root}/.ddev/perimetre-post-pull.sh"
wp() { command wp --path="${wp_root}" --skip-plugins --skip-themes "$@"; }
cfg_list() { yq -r "($1 // [])[]" "${config}"; }
die() { printf 'perimetre: %s\n' "$*" >&2; exit 1; }
drop_all_tables() {
  local tables
  tables="$(mysql -N -e 'SHOW TABLES')"
  [ -z "${tables}" ] && return 0
  # shellcheck disable=SC2016,SC2086 # backticks are SQL; table names are split on purpose
  { echo 'SET FOREIGN_KEY_CHECKS=0;'; printf 'DROP TABLE IF EXISTS `%s`;\n' ${tables}; } | mysql
}

[ -f "${downloads}/db.sql.gz" ] || die "no downloaded database to import."
[ -f "${downloads}/source.env" ] || die "${downloads}/source.env is missing; pull the database again."
# shellcheck disable=SC1091
. "${downloads}/source.env"

# WordPress core isn't in our repos. Match the server's version: download it if it's missing here,
# replace it if it differs. wp-content is never touched. Done before the import; core doesn't need
# the database.
local_wp_version="$(wp core version 2>/dev/null || true)"
if [ "${local_wp_version}" != "${SOURCE_WP_VERSION}" ]; then
  echo "WordPress core: ${local_wp_version:-missing} locally, ${SOURCE_WP_VERSION} on ${SOURCE_ENV}. Downloading ${SOURCE_WP_VERSION}..."
  wp core download --version="${SOURCE_WP_VERSION}" --skip-content --force --quiet
fi
[ -f "${wp_root}/wp-config.php" ] || die "no wp-config.php in ${wp_root}."

# The tables keep the server's prefix. If the local wp-config.php reads another one, WordPress here
# would never see them: stop before the local database is replaced. Fixed once, in wp-config.php.
# `wp config get` reads wp-config.php (and what it includes, wp-config-ddev.php) without starting
# WordPress. `wp db prefix` starts it, and fails on an empty local database ("not installed"): a
# fresh clone or a renamed project could never pull.
local_prefix="$(wp config get table_prefix 2>/dev/null || true)"
[ -n "${local_prefix}" ] || die "couldn't read the table prefix from the local wp-config.php. Nothing was imported."
if [ -n "${SOURCE_TABLE_PREFIX:-}" ] && [ "${local_prefix}" != "${SOURCE_TABLE_PREFIX}" ]; then
  rm -f "${downloads}/db.sql.gz"
  die "${SOURCE_ENV} uses the table prefix '${SOURCE_TABLE_PREFIX}', your wp-config.php reads '${local_prefix}'. Set the local prefix to '${SOURCE_TABLE_PREFIX}' (\$table_prefix in wp-config.php, or DB_PREFIX if the site's config reads it) and pull again. Your local database wasn't touched."
fi

echo "Importing the ${SOURCE_ENV} database..."
drop_all_tables
completed=""
on_exit() {
  if [ -z "${completed}" ]; then
    drop_all_tables || true
    echo "perimetre: the pull failed after the import, so the imported tables were dropped (none of it is left unscrubbed)." >&2
  fi
  rm -f "${downloads}/db.sql.gz"
}
trap on_exit EXIT
gzip -dc "${downloads}/db.sql.gz" | mysql

echo "Scrubbing personal data and secrets..."
p="${local_prefix}"
mysql <<SQL
-- Users are renamed after their role and ID (editor10, author14; "user" when they have none), and
-- the lowest-ID administrator becomes "admin", so it's clear who to log in as.
UPDATE \`${p}users\` u
  LEFT JOIN \`${p}usermeta\` m ON m.user_id = u.ID AND m.meta_key = '${p}capabilities'
SET u.user_login = CONCAT(IFNULL(NULLIF(
      LOWER(IF(m.meta_value LIKE '%"%', SUBSTRING_INDEX(SUBSTRING_INDEX(m.meta_value, '"', 2), '"', -1), '')),
    ''), 'user'), u.ID);
UPDATE \`${p}users\` u
  JOIN (SELECT MIN(user_id) AS id FROM \`${p}usermeta\`
        WHERE meta_key = '${p}capabilities' AND meta_value LIKE '%"administrator"%') a ON u.ID = a.id
SET u.user_login = 'admin';
UPDATE \`${p}users\` SET
  user_nicename = user_login, user_email = CONCAT(user_login, '@example.test'), display_name = user_login,
  user_url = '', user_activation_key = '', user_pass = MD5('password');
UPDATE \`${p}usermeta\` SET meta_value = '' WHERE meta_key IN ('first_name', 'last_name', 'description');
UPDATE \`${p}usermeta\` m JOIN \`${p}users\` u ON u.ID = m.user_id SET m.meta_value = u.user_login WHERE m.meta_key = 'nickname';
DELETE FROM \`${p}usermeta\` WHERE meta_key IN ('session_tokens', '_application_passwords');
UPDATE \`${p}comments\` SET
  comment_author = CONCAT('Commenter ', comment_ID),
  comment_author_email = CONCAT('commenter', comment_ID, '@example.test'),
  comment_author_url = '', comment_author_IP = '127.0.0.1', comment_agent = '';
UPDATE \`${p}options\` SET option_value = 'admin@example.test' WHERE option_name IN ('admin_email', 'new_admin_email');
SQL

# A site with no administrator still gets an "admin" to log in with.
if ! wp user get admin --field=ID >/dev/null 2>&1; then
  wp user create admin admin@example.test --role=administrator --user_pass=password --quiet
fi

# Form entries hold what visitors typed. Gravity Forms is in our standard stack, so it's emptied by default.
for t in gf_entry gf_entry_meta gf_entry_notes gf_draft_submissions gf_form_view; do
  mysql -e "TRUNCATE TABLE \`${p}${t}\`" 2>/dev/null || true
done

# Site-specific: plugin tables with personal data, and options holding secrets (API keys and the like).
while IFS= read -r t; do
  [ -n "${t}" ] && mysql -e "TRUNCATE TABLE \`${t//\`/}\`"
done < <(cfg_list '.scrub.empty_tables')
while IFS= read -r o; do
  [ -n "${o}" ] && { wp option delete "${o}" >/dev/null 2>&1 || true; }
done < <(cfg_list '.scrub.delete_options')

# Revalidation webhooks off (Perimetre Core), on top of the outgoing HTTP block.
if wp option get options_perimetre_webhook_enabled >/dev/null 2>&1; then
  wp option update options_perimetre_webhook_enabled 0 --quiet
fi

# Cache plugins off: there's nothing to speed up locally, and a stale page or object cache hides the
# change you're making. Only the active_plugins option changes: the plugins aren't copied yet at this
# point, and with --skip-plugins their deactivation code doesn't run.
deactivated="$(CACHE_PLUGINS='breeze cache-enabler comet-cache hummingbird-performance litespeed-cache object-cache-pro redis-cache sg-cachepress w3-total-cache wp-fastest-cache wp-optimize wp-rocket wp-super-cache' \
  wp eval '
    $cache  = explode(" ", getenv("CACHE_PLUGINS"));
    $active = (array) get_option("active_plugins", array());
    $keep   = array_values(array_filter($active, function ($p) use ($cache) { return ! in_array(dirname($p), $cache, true); }));
    if ($keep !== $active) { update_option("active_plugins", $keep); echo implode(", ", array_map("dirname", array_diff($active, $keep))); }
  ')"
[ -n "${deactivated}" ] && echo "Cache plugins deactivated: ${deactivated}"

# Point the site at DDEV. Only the host WordPress runs on is replaced: on a headless site the
# home URL is the frontend's and stays as it is.
src_host="$(printf '%s' "${SOURCE_SITEURL}" | sed -E 's#^[a-z]+://##; s#/.*$##')"
local_host="$(printf '%s' "${DDEV_PRIMARY_URL}" | sed -E 's#^[a-z]+://##; s#/.*$##')"
echo "Replacing //${src_host} with //${local_host}..."
wp search-replace "//${src_host}" "//${local_host}" --all-tables --skip-columns=guid --report-changed-only
wp search-replace "http://${local_host}" "https://${local_host}" --all-tables --skip-columns=guid --report-changed-only

if [ -f "${hook}" ]; then
  echo "Running .ddev/perimetre-post-pull.sh..."
  SOURCE_ENV="${SOURCE_ENV}" bash "${hook}"
fi

wp cache flush --quiet >/dev/null 2>&1 || true
completed=1

echo
echo "Done: ${SOURCE_ENV} database imported and scrubbed."
echo "Log in as 'admin' with 'password'. Other users are named after their role and ID (editor10), same password."
