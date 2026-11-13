#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
errors=0
nginx_pid=
tmp=$(mktemp -d "${TMPDIR:-/tmp}/template-checks.XXXXXXXX")
cleanup() {
    if [[ -n $nginx_pid ]]; then
        kill "$nginx_pid" 2>/dev/null || :
        wait "$nginx_pid" 2>/dev/null || :
    fi
    rm -rf -- "$tmp"
}
trap cleanup EXIT
fail() { printf '%s\n' "$*" >&2; errors=1; }

declare -A development_values=() production_values=()
read_ini() {
    local file=$1 name=$2 key value
    local -n values=$name
    [[ -r $file ]] || { fail "Cannot read $file"; return 1; }
    while IFS=$'\t' read -r key value; do
        values["$key"]=$value
    done < <(awk '
        /^[[:space:]]*[A-Za-z_][A-Za-z0-9_.\[\]-]*[[:space:]]*=/ {
            line = $0
            sub(/^[[:space:]]*/, "", line)
            key = line
            sub(/[[:space:]]*=.*/, "", key)
            sub(/^[^=]*=[[:space:]]*/, "", line)
            sub(/[[:space:]]*$/, "", line)
            print key "\t" line
        }
    ' "$file")
}
read_ini config/php/90-development.ini development_values
read_ini config/php/90-production.ini production_values
if [[ ${#development_values[@]} != 3 || ${development_values[date.timezone]:-} != __SERVER_TZ__ || ${development_values[error_reporting]:-} != E_ALL || ${development_values[log_errors]:-} != On ]]; then
    fail 'development profile overrides differ from recommended set'
fi
[[ ${development_values[date.timezone]:-} == *'__SERVER_TZ__'* ]] || fail 'development profile must let the installer render SERVER_TZ'
while read -r key expected; do
    [[ ${production_values[$key]:-} == "$expected" ]] || fail "production profile $key=${production_values[$key]:-<missing>}, expected $expected"
done <<'VALUES'
error_reporting E_ALL & ~E_DEPRECATED
log_errors On
display_errors Off
display_startup_errors Off
session.use_strict_mode 1
session.cookie_secure On
session.cookie_httponly On
session.cookie_samesite Lax
max_execution_time 600
max_input_time 1000
memory_limit 512M
post_max_size 64M
upload_max_filesize 50M
max_file_uploads 20
opcache.memory_consumption 512
opcache.max_accelerated_files 20000
opcache.validate_timestamps 1
opcache.save_comments 1
VALUES
[[ ${production_values[date.timezone]:-} == *'__SERVER_TZ__'* ]] || fail 'production profile must let the installer render SERVER_TZ'

if command -v php >/dev/null 2>&1; then
    sed 's/__SERVER_TZ__/Asia\/Jakarta/g' config/php/90-production.ini > "$tmp/production.ini"
    sed 's/__SERVER_TZ__/Asia\/Jakarta/g' config/php/90-development.ini > "$tmp/development.ini"
    if ! output=$(php -n -c "$tmp/production.ini" -r 'echo ini_get("session.use_strict_mode"), "|", ini_get("display_startup_errors"), "|", ini_get("date.timezone");' 2>"$tmp/php.err") || [[ $output != '1||Asia/Jakarta' ]]; then
        fail "production INI parse/effective values: $output $(<"$tmp/php.err")"
    fi
    if ! output=$(php -n -c "$tmp/development.ini" -r 'echo ini_get("date.timezone"), "|", (ini_get("log_errors") ? "on" : "off"), "|", (ini_get("error_reporting") == (string) E_ALL ? "all" : "other");' 2>"$tmp/php.err") || [[ $output != 'Asia/Jakarta|on|all' ]]; then
        fail "development INI parse/effective values: $output $(<"$tmp/php.err")"
    fi
else
    echo 'SKIP: PHP runtime checks (php not found)'
fi

for mode in localhost server; do
    if ! awk '
        /^[[:space:]]*client_max_body_size[[:space:]]+[^[:space:]]+[[:space:]]*;/ {
            count++
            value = $0
            sub(/^[[:space:]]*client_max_body_size[[:space:]]+/, "", value)
            sub(/[[:space:]]*;.*/, "", value)
            if (value != "64M") bad = 1
        }
        END { exit !(count == 1 && !bad) }
    ' "config/nginx/$mode.nginx.conf"; then
        fail "$mode: expected client_max_body_size 64M"
    fi
done
security_rule=$'location ~ "^/(?!\\.well-known/acme-challenge/)\\.|^/[^/]+/(?:[^/]+/)*\\." {\n    deny all;\n}'
if [[ $(<config/nginx/conf-security.conf) != *"$security_rule"* ]]; then
    fail 'Nginx hidden-path deny rule missing'
fi

if ! command -v nginx >/dev/null 2>&1; then
    echo 'SKIP: Nginx runtime checks (nginx not found)'
elif ! command -v curl >/dev/null 2>&1; then
    echo 'SKIP: Nginx runtime checks (curl not found)'
else
    mkdir -p "$tmp/html/.well-known/acme-challenge" "$tmp/html/nested/.git"
    printf challenge > "$tmp/html/.well-known/acme-challenge/token"
    printf secret > "$tmp/html/.well-known/acme-challenge/.secret"
    printf 'fake fixture' > "$tmp/html/.fake-hidden"
    printf secret > "$tmp/html/nested/.git/config"
    printf secret > "$tmp/html/nested/.hidden.php"
    cat > "$tmp/nginx.conf" <<CONFIG
pid $tmp/nginx.pid;
error_log $tmp/error.log;
events { worker_connections 32; }
http {
  access_log off;
  server {
    listen unix:$tmp/nginx.sock;
    root $tmp/html;
    include $root/config/nginx/conf-security.conf;
    location / { try_files \$uri =404; }
    location ~ \.php\$ { return 200 "php"; }
  }
}
CONFIG
    if ! nginx -t -p "$tmp" -c "$tmp/nginx.conf" >"$tmp/nginx-test.out" 2>&1; then
        fail "nginx -t failed: $(<"$tmp/nginx-test.out")"
    else
        nginx -p "$tmp" -c "$tmp/nginx.conf" -g 'daemon off;' >/dev/null 2>&1 &
        nginx_pid=$!
        for ((attempt=0; attempt<50; attempt++)); do
            [[ -S $tmp/nginx.sock ]] && break
            sleep 0.1
        done
        while read -r path expected; do
            if ! status=$(curl --unix-socket "$tmp/nginx.sock" --max-time 2 -sS -o /dev/null -w '%{http_code}' "http://localhost$path"); then
                status='request failed'
            fi
            [[ $status == "$expected" ]] || fail "nginx $path: $status, expected $expected"
        done <<'PATHS'
/.env 403
/.fake-hidden 403
/nested/.git/config 403
/nested/.hidden.php 403
/.well-known/other 403
/nested/.well-known/acme-challenge/token 403
/.well-known/acme-challenge/.secret 403
/.well-known/acme-challenge/token 200
PATHS
    fi
fi

(( errors == 0 )) || exit 1
echo 'Template checks passed'
