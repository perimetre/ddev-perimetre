#!/usr/bin/env bash
#ddev-generated
# Perimetre add-on self-update, host side. Runs before `ddev pull`, `ddev pull-uploads` and `ddev backup`, from the
# project root. If a newer release is out (or the site pins another version with addon_version in
# .ddev/perimetre.yaml), it installs that version, prints its release notes and stops, so the new
# version only runs on the next pull, once the developer has seen what changed. Committing the
# updated files is the developer's choice.
#
# Exits 0 when there's nothing to do or the check can't be made (offline: the pull goes on with the
# installed version), 1 after an update (the pull stops).
#
# The update replaces this file while it runs, and bash reads a script as it goes: everything is in
# main(), and the call and the exit share the last line, so nothing is read from the new file.

set -u -o pipefail

main() {
  local repo="perimetre/ddev-perimetre"
  local manifest=".ddev/addon-metadata/perimetre/manifest.yaml"
  local downloads=".ddev/.downloads"
  local installed pin target json newest notes

  [ -f "${manifest}" ] || return 0
  installed="$(sed -n 's/^version: *//p' "${manifest}" | tr -d '"' | sed -n 1p)"
  # Installed from a folder or a branch (someone working on the add-on): leave it alone.
  case "${installed}" in v[0-9]*) ;; *) return 0 ;; esac

  # shellcheck disable=SC2016 # yq's expression, not the shell's
  pin="$(ddev exec --raw -- yq -r '.addon_version // ""' /var/www/html/.ddev/perimetre.yaml 2>/dev/null || true)"
  if [ -n "${pin}" ]; then
    [ "${pin}" = "${installed}" ] && return 0
    target="${pin}"
  else
    json="$(curl -fsSL --max-time 5 -H 'Accept: application/vnd.github+json' "https://api.github.com/repos/${repo}/releases/latest" 2>/dev/null)" || {
      echo "perimetre: couldn't check for a newer add-on release; going on with ${installed}." >&2
      return 0
    }
    target="$(printf '%s\n' "${json}" | grep -o '"tag_name": *"[^"]*"' | sed -n '1s/.*"\([^"]*\)"$/\1/p')"
    [ -n "${target}" ] || return 0
    newest="$(printf '%s\n%s\n' "${installed}" "${target}" | sort -V | tail -n 1)"
    [ "${newest}" = "${installed}" ] && return 0
  fi

  echo "Updating the Perimetre add-on from ${installed} to ${target}..."
  if ! ddev add-on get "${repo}" --version "${target}" >/dev/null 2>&1; then
    echo "perimetre: the update to ${target} failed; going on with ${installed}." >&2
    return 0
  fi

  # The release notes, read with the yq inside the web container (the host needs nothing extra).
  notes=""
  mkdir -p "${downloads}"
  if curl -fsSL --max-time 5 -H 'Accept: application/vnd.github+json' \
      "https://api.github.com/repos/${repo}/releases/tags/${target}" -o "${downloads}/perimetre-release.json" 2>/dev/null; then
    ddev mutagen sync >/dev/null 2>&1 || true
    notes="$(ddev exec --raw -- yq -p json -r '.body // ""' /var/www/html/.ddev/.downloads/perimetre-release.json 2>/dev/null || true)"
    rm -f "${downloads}/perimetre-release.json"
  fi

  echo
  echo "The Perimetre add-on was updated from ${installed} to ${target}."
  if [ -n "${notes}" ]; then
    echo "What changed in ${target}:"
    echo
    printf '%s\n' "${notes}" | sed 's/^/  /'
    echo
  fi
  echo "All releases: https://github.com/${repo}/releases"
  echo
  echo "The update changed files in .ddev/. You can commit them on their own, or not."
  echo "To keep going: 'ddev restart', then run the command again."
  return 1
}

main "$@"; exit $?
