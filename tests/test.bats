#!/usr/bin/env bats

# Bats is a testing framework for Bash
# Documentation https://bats-core.readthedocs.io/en/stable/
# Bats libraries documentation https://github.com/ztombol/bats-docs

# For local tests, install bats-core, bats-assert, bats-file, bats-support
# And run this in the add-on root directory:
#   bats ./tests/test.bats
# To exclude release tests:
#   bats ./tests/test.bats --filter-tags '!release'
# For debugging:
#   bats ./tests/test.bats --show-output-of-passing-tests --verbose-run --print-output-on-failure

setup() {
  set -eu -o pipefail

  # Override this variable for your add-on:
  export GITHUB_REPO=perimetre/ddev-perimetre

  TEST_BREW_PREFIX="$(brew --prefix 2>/dev/null || true)"
  export BATS_LIB_PATH="${BATS_LIB_PATH}:${TEST_BREW_PREFIX}/lib:/usr/lib/bats"
  bats_load_library bats-assert
  bats_load_library bats-file
  bats_load_library bats-support

  export DIR="$(cd "$(dirname "${BATS_TEST_FILENAME}")/.." >/dev/null 2>&1 && pwd)"
  export PROJNAME="test-$(basename "${GITHUB_REPO}")"
  mkdir -p "${HOME}/tmp"
  export TESTDIR="$(mktemp -d "${HOME}/tmp/${PROJNAME}.XXXXXX")"
  export DDEV_NONINTERACTIVE=true
  export DDEV_NO_INSTRUMENTATION=true
  export CI=true
  ddev delete -Oy "${PROJNAME}" >/dev/null 2>&1 || true
  cd "${TESTDIR}"
  run ddev config --project-name="${PROJNAME}" --project-tld=ddev.site
  assert_success
  run ddev start -y
  assert_success
}

health_checks() {
  # The add-on's files are in place
  assert_file_exist .ddev/providers/prod.yaml
  assert_file_exist .ddev/providers/staging.yaml
  assert_file_exist .ddev/perimetre/pull.sh
  assert_file_exist .ddev/commands/host/pull-uploads
  assert_file_exist .ddev/nginx/perimetre-media.conf

  # The media rules were generated at start (proxy off until a first pull)
  run ddev exec cat /tmp/perimetre/nginx-media.conf
  assert_success
  assert_output --partial "Perimetre media proxy: off"

  # The local guard is loaded for PHP, and blocks outgoing HTTP
  # (php -r skips auto_prepend_file, so run a file)
  run ddev exec 'printf "%s" "<?php echo ini_get(\"auto_prepend_file\"), \" \", var_export(defined(\"WP_HTTP_BLOCK_EXTERNAL\"), true);" > /tmp/probe.php && php /tmp/probe.php'
  assert_success
  assert_output "/var/www/html/.ddev/perimetre/guard.php true"

  # Without the site's settings, a pull stops with a clear message
  run ddev pull prod -y
  assert_failure
  assert_output --partial ".ddev/perimetre.yaml is missing"
}

teardown() {
  set -eu -o pipefail
  ddev delete -Oy "${PROJNAME}" >/dev/null 2>&1
  # Persist TESTDIR if running inside GitHub Actions. Useful for uploading test result artifacts
  # See example at https://github.com/ddev/github-action-add-on-test#preserving-artifacts
  if [ -n "${GITHUB_ENV:-}" ]; then
    [ -e "${GITHUB_ENV:-}" ] && echo "TESTDIR=${HOME}/tmp/${PROJNAME}" >> "${GITHUB_ENV}"
  else
    [ "${TESTDIR}" != "" ] && rm -rf "${TESTDIR}"
  fi
}

@test "install from directory" {
  set -eu -o pipefail
  echo "# ddev add-on get ${DIR} with project ${PROJNAME} in $(pwd)" >&3
  run ddev add-on get "${DIR}"
  assert_success
  run ddev restart -y
  assert_success
  health_checks
  # Not in health_checks until a release ships it: the release test installs the last release
  assert_file_exist .ddev/providers/dev.yaml
  assert_file_exist .ddev/perimetre/update.sh
  assert_file_exist .ddev/perimetre/common.sh
  assert_file_exist .ddev/perimetre/backup.sh
  assert_file_exist .ddev/commands/host/backup
  assert_file_exist .ddev/perimetre/push.sh
  assert_file_exist .ddev/commands/host/push-to
  # Without the site's settings, a push stops before doing anything
  run ddev push-to staging --dry-run
  assert_failure
  assert_output --partial ".ddev/perimetre.yaml is missing"
  # Without the site's settings, a backup stops with a clear message too
  run ddev backup prod
  assert_failure
  assert_output --partial ".ddev/perimetre.yaml is missing"

  # Environments beyond prod, staging and dev get a provider at start; one the add-on didn't write is left alone
  printf 'environments:\n  prod: {host: 203.0.113.10, path: /p}\n  na-prod: {host: 203.0.113.11, path: /p}\n  pantheon: {host: 203.0.113.12, path: /p}\n' > .ddev/perimetre.yaml
  run ddev restart -y
  assert_success
  assert_file_contains .ddev/providers/na-prod.yaml "pull.sh db na-prod"
  assert_file_not_contains .ddev/providers/pantheon.yaml "perimetre"
  # Taken out of the settings, its provider goes
  printf 'environments:\n  prod: {host: 203.0.113.10, path: /p}\n' > .ddev/perimetre.yaml
  run ddev restart -y
  assert_success
  assert_file_not_exist .ddev/providers/na-prod.yaml
  assert_file_exist .ddev/providers/pantheon.yaml
}

# bats test_tags=release
@test "install from release" {
  set -eu -o pipefail
  echo "# ddev add-on get ${GITHUB_REPO} with project ${PROJNAME} in $(pwd)" >&3
  run ddev add-on get "${GITHUB_REPO}"
  assert_success
  run ddev restart -y
  assert_success
  health_checks
}
