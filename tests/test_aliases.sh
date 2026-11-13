#!/usr/bin/env bash
# Isolated regression tests: no database or privileged commands are invoked.
set -u

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/aliases-test.XXXXXXXX") || exit 1
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/work"
export TEST_DIR="$tmp" PATH="$tmp/bin:$PATH"

cat >"$tmp/bin/sudo" <<'EOF'
#!/usr/bin/env bash
exec "$@"
EOF
cat >"$tmp/bin/mariadb" <<'EOF'
#!/usr/bin/env bash
if [[ ${1:-} == -e ]]; then
  printf 'Database\napp\n'
  exit "${LIST_STATUS:-0}"
fi
cat >"$TEST_DIR/imported.sql"
exit "${IMPORT_STATUS:-0}"
EOF
cat >"$tmp/bin/mariadb-dump" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$TEST_DIR/dump.calls"
cat "$TEST_DIR/source.sql"
exit "${DUMP_STATUS:-0}"
EOF
cat >"$tmp/bin/pigz" <<'EOF'
#!/usr/bin/env bash
if [[ ${COMPRESS_STATUS:-0} != 0 ]]; then
  printf 'partial compressed output'
  exit "$COMPRESS_STATUS"
fi
exec /usr/bin/gzip "$@"
EOF
cat >"$tmp/bin/gunzip" <<'EOF'
#!/usr/bin/env bash
if [[ ${DECOMPRESS_STATUS:-0} != 0 ]]; then
  printf 'partial SQL'
  exit "$DECOMPRESS_STATUS"
fi
exec /usr/bin/gunzip "$@"
EOF
chmod +x "$tmp/bin/"*
mkdir "$tmp/no-pigz"
for cmd in sudo mariadb mariadb-dump; do ln -s "$tmp/bin/$cmd" "$tmp/no-pigz/$cmd"; done
for cmd in bash awk mktemp rm mv cat; do ln -s "/usr/bin/$cmd" "$tmp/no-pigz/$cmd"; done
ln -s "$tmp/bin/pigz" "$tmp/no-pigz/gzip"
cat >"$tmp/source.sql" <<'EOF'
/*!50013 DEFINER=`root`@`localhost` SQL SECURITY DEFINER */
INSERT INTO `app`.`settings` VALUES ('literal DEFINER=`x`@`y` * and `app`. must remain');
EOF

source "$root/config/.bash_aliases"
cd "$tmp/work" || exit 1

check_no_temp() {
  local found
  found=$(find . -maxdepth 1 -type f ! -name 'app.sql.gz' -print)
  [[ -z "$found" ]] || { printf 'Unexpected temporary files: %s\n' "$found" >&2; return 1; }
}

export_success() {
  mdbexp app || return 1
  /usr/bin/gunzip -c app.sql.gz >"$TEST_DIR/exported.sql" || return 1
  cmp "$TEST_DIR/source.sql" "$TEST_DIR/exported.sql" || return 1
  grep -q -- '--single-transaction --events --routines --flush-privileges app' "$TEST_DIR/dump.calls" || return 1
  check_no_temp
}
list_failure() {
  printf 'existing backup' >app.sql.gz
  : >"$TEST_DIR/dump.calls"
  LIST_STATUS=7 mdbexp app && return 1
  [[ $(<app.sql.gz) == 'existing backup' && ! -s "$TEST_DIR/dump.calls" ]] || return 1
  check_no_temp
}
dump_failure() {
  printf 'existing backup' >app.sql.gz
  DUMP_STATUS=8 mdbexp app && return 1
  [[ $(<app.sql.gz) == 'existing backup' ]] || return 1
  check_no_temp || return 1
  rm app.sql.gz
  DUMP_STATUS=8 mdbexp app && return 1
  [[ ! -e app.sql.gz ]] && check_no_temp
}
compression_failure() {
  printf 'existing backup' >app.sql.gz
  COMPRESS_STATUS=9 mdbexp app && return 1
  [[ $(<app.sql.gz) == 'existing backup' ]] || return 1
  check_no_temp
}
gzip_fallback() {
  PATH="$TEST_DIR/no-pigz" mdbexp app || return 1
  /usr/bin/gunzip -c app.sql.gz >"$TEST_DIR/exported.sql" || return 1
  cmp "$TEST_DIR/source.sql" "$TEST_DIR/exported.sql" || return 1
  printf 'existing backup' >app.sql.gz
  PATH="$TEST_DIR/no-pigz" COMPRESS_STATUS=9 mdbexp app && return 1
  [[ $(<app.sql.gz) == 'existing backup' ]] && check_no_temp
}
import_success() {
  /usr/bin/gzip -c "$TEST_DIR/source.sql" >app.sql.gz
  mdbimp app.sql.gz app || return 1
  cmp "$TEST_DIR/source.sql" "$TEST_DIR/imported.sql" || return 1
  mdbimp "$TEST_DIR/source.sql" app || return 1
  cmp "$TEST_DIR/source.sql" "$TEST_DIR/imported.sql"
}
decompression_failure() {
  DECOMPRESS_STATUS=10 mdbimp app.sql.gz app && return 1
  return 0
}
import_failure() {
  IMPORT_STATUS=11 mdbimp app.sql.gz app && return 1
  IMPORT_STATUS=11 mdbimp "$TEST_DIR/source.sql" app && return 1
  return 0
}
caller_options() {
  local before after
  set +o pipefail
  before=$(set +o)
  mdbexp app || return 1
  mdbimp app.sql.gz app || return 1
  DECOMPRESS_STATUS=10 mdbimp app.sql.gz app && return 1
  after=$(set +o)
  [[ "$before" == "$after" ]] || return 1
  set -o pipefail
  before=$(set +o)
  mdbexp app || return 1
  mdbimp app.sql.gz app || return 1
  DUMP_STATUS=8 mdbexp app && return 1
  after=$(set +o)
  [[ "$before" == "$after" ]]
}
zsh_compatibility() {
  if ! command -v zsh >/dev/null 2>&1; then
    printf 'SKIP zsh compatibility (zsh unavailable)\n'
    return 0
  fi
  zsh -c '
    source "$1"
    unsetopt pipefail
    mdbexp app || exit 1
    [[ $options[pipefail] == off ]] || exit 1
    /usr/bin/gunzip -c app.sql.gz >"$TEST_DIR/exported.sql" || exit 1
    cmp "$TEST_DIR/source.sql" "$TEST_DIR/exported.sql" || exit 1
    mdbimp app.sql.gz app || exit 1
    cmp "$TEST_DIR/source.sql" "$TEST_DIR/imported.sql" || exit 1
    DECOMPRESS_STATUS=10 mdbimp app.sql.gz app && exit 1
    [[ $options[pipefail] == off ]] || exit 1
    setopt pipefail
    DUMP_STATUS=8 mdbexp app && exit 1
    [[ $options[pipefail] == on ]] || exit 1
    exit 0
  ' zsh "$root/config/.bash_aliases"
}

failed=0
for test in export_success list_failure dump_failure compression_failure gzip_fallback import_success decompression_failure import_failure caller_options zsh_compatibility; do
  if ( "$test" ); then
    printf 'PASS %s\n' "$test"
  else
    printf 'FAIL %s\n' "$test" >&2
    failed=$((failed + 1))
  fi
done
[[ $failed == 0 ]]
