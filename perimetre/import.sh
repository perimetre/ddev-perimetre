#!/usr/bin/env bash
#ddev-generated
# Perimetre pull, web container side. Called by .ddev/providers/<env>.yaml after the download.
# Imports the database, points it at the local site, scrubs it, then runs the site's own hook.
# The scrub always runs with the import: a pulled database is never left unscrubbed.

set -eu -o pipefail

root=/var/www/html
downloads="${root}/.ddev/.downloads"
config="${root}/.ddev/perimetre.yaml"
hook="${root}/.ddev/perimetre-post-pull.sh"
wp() { command wp --path="${root}/${DDEV_DOCROOT:-}" --skip-plugins --skip-themes "$@"; }
cfg_list() { yq -r "($1 // [])[]" "${config}"; }
die() { printf 'perimetre: %s\n' "$*" >&2; exit 1; }

[ -f "${downloads}/db.sql.gz" ] || die "no downloaded database to import."
[ -f "${downloads}/source.env" ] || die "${downloads}/source.env is missing; pull the database again."
# shellcheck disable=SC1091
. "${downloads}/source.env"

echo "Importing the ${SOURCE_ENV} database..."
tables="$(mysql -N -e 'SHOW TABLES')"
if [ -n "${tables}" ]; then
  # shellcheck disable=SC2016,SC2086 # backticks are SQL; table names are split on purpose
  { echo 'SET FOREIGN_KEY_CHECKS=0;'; printf 'DROP TABLE IF EXISTS `%s`;\n' ${tables}; } | mysql
fi
gzip -dc "${downloads}/db.sql.gz" | mysql

# Point the site at DDEV. Only the host WordPress runs on is replaced: on a headless site the
# home URL is the frontend's and stays as it is.
src_host="$(printf '%s' "${SOURCE_SITEURL}" | sed -E 's#^[a-z]+://##; s#/.*$##')"
local_host="$(printf '%s' "${DDEV_PRIMARY_URL}" | sed -E 's#^[a-z]+://##; s#/.*$##')"
echo "Replacing //${src_host} with //${local_host}..."
wp search-replace "//${src_host}" "//${local_host}" --all-tables --skip-columns=guid --report-changed-only
wp search-replace "http://${local_host}" "https://${local_host}" --all-tables --skip-columns=guid --report-changed-only

echo "Scrubbing personal data and secrets..."
p="$(wp db prefix)"
mysql <<SQL
UPDATE \`${p}users\` SET
  user_login = CONCAT('user', ID), user_nicename = CONCAT('user', ID),
  user_email = CONCAT('user', ID, '@example.test'), display_name = CONCAT('User ', ID),
  user_url = '', user_activation_key = '', user_pass = MD5('password');
UPDATE \`${p}usermeta\` SET meta_value = '' WHERE meta_key IN ('first_name', 'last_name', 'description');
UPDATE \`${p}usermeta\` SET meta_value = CONCAT('user', user_id) WHERE meta_key = 'nickname';
DELETE FROM \`${p}usermeta\` WHERE meta_key IN ('session_tokens', '_application_passwords');
UPDATE \`${p}comments\` SET
  comment_author = CONCAT('Commenter ', comment_ID),
  comment_author_email = CONCAT('commenter', comment_ID, '@example.test'),
  comment_author_url = '', comment_author_IP = '127.0.0.1', comment_agent = '';
UPDATE \`${p}options\` SET option_value = 'admin@example.test' WHERE option_name IN ('admin_email', 'new_admin_email');
SQL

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
  wp option update options_perimetre_webhook_enabled 0
fi

if [ -f "${hook}" ]; then
  echo "Running .ddev/perimetre-post-pull.sh..."
  SOURCE_ENV="${SOURCE_ENV}" bash "${hook}"
fi

wp cache flush >/dev/null 2>&1 || true
rm -f "${downloads}/db.sql.gz"

echo
echo "Done: ${SOURCE_ENV} database imported and scrubbed. Every user's password is 'password'."
echo "Administrators: $(wp user list --role=administrator --field=user_login | paste -sd ' ' -)"
