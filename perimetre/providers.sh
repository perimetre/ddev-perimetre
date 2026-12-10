#!/usr/bin/env bash
#ddev-generated
# Perimetre providers, web container side. Runs after every `ddev start` (post-start hook in
# .ddev/config.perimetre.yaml). The add-on ships providers for prod, staging and dev; for any other
# environment in the site's .ddev/perimetre.yaml (na-prod, eu-staging...), this writes
# .ddev/providers/<env>.yaml, so `ddev pull <env>` works. It removes the ones it wrote for environments
# no longer listed, and never touches a provider file it didn't write (those lack the marker line).

set -u -o pipefail

dir=/var/www/html/.ddev
config="${dir}/perimetre.yaml"
providers="${dir}/providers"
marker="#perimetre-environment-provider"

envs=""
if [ -f "${config}" ]; then
  # shellcheck disable=SC2016 # yq's expression, not the shell's
  envs="$(yq -r '(.environments // {}) | keys | .[]' "${config}" 2>/dev/null)" || {
    echo "perimetre: couldn't read .ddev/perimetre.yaml; providers left as they are." >&2
    exit 0
  }
fi

listed() { printf '%s\n' "${envs}" | grep -qxF "$1"; }

provider() {
  cat <<EOF
${marker}
# Perimetre: \`ddev pull $1\` copies the $1 database (scrubbed) and the plugins git doesn't track.
# Written by the add-on at \`ddev start\` from the $1 environment in .ddev/perimetre.yaml, and removed
# when that environment is. Don't edit it; commit it, so others can pull $1 before their next restart.

db_pull_command:
  command: bash .ddev/perimetre/update.sh && bash .ddev/perimetre/pull.sh db $1
  service: host

db_import_command:
  command: bash /var/www/html/.ddev/perimetre/import.sh
  service: web

files_pull_command:
  command: bash .ddev/perimetre/pull.sh code $1
  service: host

files_import_command:
  command: "true"
  service: web
EOF
}

mkdir -p "${providers}"

while IFS= read -r env; do
  [ -n "${env}" ] || continue
  case "${env}" in prod|staging|dev) continue ;; esac   # shipped by the add-on
  if ! printf '%s' "${env}" | grep -qE '^[a-z0-9][a-z0-9_-]*$'; then
    echo "perimetre: the environment '${env}' needs a name of a-z, 0-9, - and _ only; no provider written for it." >&2
    continue
  fi
  file="${providers}/${env}.yaml"
  if [ -f "${file}" ] && ! grep -qxF "${marker}" "${file}"; then
    echo "perimetre: .ddev/providers/${env}.yaml isn't the add-on's, so \`ddev pull ${env}\` runs that file instead." >&2
    continue
  fi
  content="$(provider "${env}")"
  # Unchanged files aren't rewritten: no churn for git or Mutagen.
  [ -f "${file}" ] && [ "$(cat "${file}")" = "${content}" ] && continue
  printf '%s\n' "${content}" > "${file}"
  echo "perimetre: wrote .ddev/providers/${env}.yaml for \`ddev pull ${env}\`."
done <<< "${envs}"

for file in "${providers}"/*.yaml; do
  if [ ! -f "${file}" ] || ! grep -qxF "${marker}" "${file}"; then continue; fi
  env="$(basename "${file}" .yaml)"
  listed "${env}" && continue
  rm -f "${file}"
  echo "perimetre: removed .ddev/providers/${env}.yaml (no '${env}' environment in .ddev/perimetre.yaml anymore)."
done
