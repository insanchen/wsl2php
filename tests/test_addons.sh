#!/usr/bin/env bash
set -Eeuo pipefail

PROJECT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)

if [[ ${1:-} == --case ]]; then
  case_name=$2
  fixture=$3
  sed '$d' "$PROJECT/install.sh" > "$fixture/loader.sh"
  source "$fixture/loader.sh"
  PRIVATE_DIR="$fixture/hooks"
  LOG="$fixture/events"
  export LOG
  mkdir -p "$PRIVATE_DIR/scripts"
  INSTALL_PHP=N INSTALL_NGINX=N INSTALL_APACHE=N INSTALL_MARIADB=N
  INSTALL_REDIS=N INSTALL_PHPMYADMIN=N INSTALL_ADDONS=Y
  SERVER_NAME=localhost SERVER_ROOT="$fixture" SERVER_APP=app
  load_env() { :; }
  validate_config() { :; }
  preflight() { :; }
  show_plan() { :; }
  confirm_or_configure() { :; }
  root() { :; }
  setup_php_repository() { :; }
  package_plan() { PACKAGES=(); }
  install_user_tools() { :; }
  install_composer() { :; }
  install_phpmyadmin() { :; }
  config_environment() { :; }
  safe_source_private_restore() { :; }
  config_timezone() { :; }
  enable_services() { echo prerequisites >> "$LOG"; }
  verify_services() { :; }
  ui_footer() { echo success >> "$LOG"; }

  hook="$PRIVATE_DIR/scripts/addons.sh"
  case "$case_name" in
    definition)
      printf '%s\n' 'echo source >> "$LOG"' 'install_addons() { echo entry >> "$LOG"; }' > "$hook" ;;
    top)
      printf '%s\n' 'echo source >> "$LOG"' > "$hook" ;;
    disabled)
      printf '%s\n' 'echo source >> "$LOG"' > "$hook"
      INSTALL_ADDONS=N
      install_addons() { echo entry >> "$LOG"; } ;;
    missing)
      install_addons() { echo entry >> "$LOG"; } ;;
    failure)
      printf '%s\n' 'echo source >> "$LOG"' 'false' 'install_addons() { echo entry >> "$LOG"; }' > "$hook" ;;
    entry_failure)
      printf '%s\n' 'echo source >> "$LOG"' 'install_addons() { echo entry >> "$LOG"; false; }' > "$hook" ;;
    mode)
      printf '%s\n' 'echo source >> "$LOG"' > "$hook"
      chmod 644 "$hook" ;;
    symlink)
      printf '%s\n' 'echo source >> "$LOG"' > "$fixture/target"
      chmod 600 "$fixture/target"
      ln -s "$fixture/target" "$hook" ;;
  esac
  if [[ -f $hook && ! -L $hook && $case_name != mode ]]; then chmod 600 "$hook"; fi
  main --yes
  exit
fi

fixture=$(mktemp -d "${TMPDIR:-/tmp}/test-addons.XXXXXX") || exit 1
trap 'rm -rf -- "$fixture"' EXIT
failed=0
check() {
  local name=$1 expected_status=$2 expected_events=$3 status=0
  mkdir -p "$fixture/$name"
  bash "$0" --case "$name" "$fixture/$name" > "$fixture/$name/output" 2>&1 || status=$?
  local events=""
  [[ ! -f "$fixture/$name/events" ]] || events=$(<"$fixture/$name/events")
  if [[ $status != "$expected_status" || $events != "$expected_events" ]]; then
    printf 'FAIL %s: status=%s events=%q\n' "$name" "$status" "$events" >&2
    failed=1
  else
    printf 'PASS %s\n' "$name"
  fi
}
check definition 0 $'prerequisites\nsource\nentry\nsuccess'
check top 0 $'prerequisites\nsource\nsuccess'
check disabled 0 $'prerequisites\nsuccess'
check missing 0 $'prerequisites\nsuccess'
check failure 1 $'prerequisites\nsource'
check entry_failure 1 $'prerequisites\nsource\nentry'
check mode 1 'prerequisites'
check symlink 1 'prerequisites'
exit "$failed"
