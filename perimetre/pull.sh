#!/usr/bin/env bash
#ddev-generated
# Perimetre pull, host side. Called by .ddev/providers/<env>.yaml, from the project root.
# Runs on the developer's machine so it uses their own SSH key and git email:
# nothing about the developer is stored in the project.
#
#   pull.sh auth <env>   check the site config and that the SSH login works
#   pull.sh db <env>     stream a database export to .ddev/.downloads/db.sql.gz
#   pull.sh code <env>   copy the plugins and themes git doesn't track

set -eu -o pipefail

step="${1:?usage: pull.sh auth|db|code <env>}"
env="${2:?usage: pull.sh auth|db|code <env>}"

config=".ddev/perimetre.yaml"
downloads=".ddev/.downloads"

die() { printf 'perimetre: %s\n' "$*" >&2; exit 1; }

[ -f "${config}" ] || die "${config} is missing. The wp-project-setup skill writes it; see the add-on README."

# The config is YAML; read it with the yq inside the web container, so the host needs nothing extra.
cfg() {
  ddev exec --raw -- yq -r "$1 // \"\"" "/var/www/html/${config}" 2>/dev/null
}

project="$(cfg '.project')"
host="$(cfg ".environments.${env}.host")"
path="$(cfg ".environments.${env}.path")"
docroot="$(ddev exec --raw -- yq -r '.docroot // ""' /var/www/html/.ddev/config.yaml 2>/dev/null)"

[ -n "${project}" ] || die "'project' is not set in ${config}."
[ -n "${host}" ] && [ -n "${path}" ] || die "no '${env}' environment (host and path) in ${config}."

# SSH username: <user part of the developer's git email>-<project>-<env>.
# PERIMETRE_SSH_USER overrides it, for a developer whose email doesn't match their Cloudways user.
if [ -n "${PERIMETRE_SSH_USER:-}" ]; then
  user="${PERIMETRE_SSH_USER}"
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

case "${step}" in
  auth)
    echo "Connecting to ${env} as ${target}..."
    remote "cd ${qpath} && wp core is-installed" \
      || die "can't reach WordPress at ${target}:${path}. Check the user exists with your SSH key, and the path in ${config}."
    ;;

  db)
    mkdir -p "${downloads}"
    echo "Exporting the ${env} database..."
    remote "cd ${qpath} && wp db export - --single-transaction --quick --lock-tables=false | gzip -c" \
      > "${downloads}/db.sql.gz"
    gzip -t "${downloads}/db.sql.gz" || die "the database export is incomplete."
    # The URLs the import step replaces with the local one.
    {
      printf 'SOURCE_ENV=%q\n' "${env}"
      printf 'SOURCE_SITEURL=%q\n' "$(remote "cd ${qpath} && wp option get siteurl")"
      printf 'SOURCE_HOME=%q\n' "$(remote "cd ${qpath} && wp option get home")"
    } > "${downloads}/source.env"
    ;;

  code)
    # Plugins and themes git tracks are ours: never overwritten. Everything else comes from the server.
    # Nothing local is deleted, so an untracked plugin someone is working on survives.
    for kind in plugins themes; do
      local_dir="${docroot:+${docroot}/}wp-content/${kind}"
      mkdir -p "${local_dir}"
      excludes=()
      while IFS= read -r name; do
        [ -n "${name}" ] && excludes+=("--exclude=/${name}")
      done < <(git ls-files -- "${local_dir}" | sed "s#^${local_dir}/##" | cut -d/ -f1 | sort -u)
      echo "Copying ${kind} from ${env} (${#excludes[@]} tracked by git, skipped)..."
      rsync -az -e "ssh ${ssh_opts[*]}" ${excludes[@]+"${excludes[@]}"} \
        "${target}:${path}/wp-content/${kind}/" "${local_dir}/"
    done
    ;;

  *)
    die "unknown step '${step}'."
    ;;
esac
