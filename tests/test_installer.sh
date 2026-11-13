#!/usr/bin/env bash
# Regression tests for installer functions. No installer main, sudo or services run.
set -u

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/installer-test.XXXXXXXX") || exit 1
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp/etc"
# Rewrite filesystem paths as well as removing the entry point: shell globbing in
# config_php happens before root() receives its arguments.
sed -e '${/^main "\$@"$/d;}' -e "s|/etc/|$tmp/etc/|g" \
  "$repo/install.sh" > "$tmp/functions.sh"
source "$tmp/functions.sh"
trap 'rm -rf -- "$tmp"' EXIT
trap - ERR
set +e
SCRIPT_DIR=$repo
PRIVATE_DIR=$tmp/no-private
export TMPDIR=$tmp

# Strict allowlist: no privileged commands, real services, network or paths
# outside the sandbox/public templates. SQL calls are captured, never executed.
root() {
  local cmd=$1 arg
  shift
  printf '%s' "$cmd" >> "$tmp/calls"
  printf ' <%s>' "$@" >> "$tmp/calls"
  printf '\n' >> "$tmp/calls"
  case $cmd in
    mariadb)
      printf '%s\n' "$@" > "$tmp/sql.args"
      command cat > "$tmp/sql.input"
      return ;;
    a2enmod|a2dissite|a2ensite|a2enconf|a2disconf|apache2ctl|mariadbd)
      return 0 ;;
    curl)
      [[ $1 == -fsSLo && $2 == "$tmp"/* && $3 == https://packages.sury.org/debsuryorg-archive-keyring.deb ]] || return 1
      printf 'fake keyring package\n' > "$2" ;;
    dpkg|apt-get|add-apt-repository|usermod)
      return 0 ;;
    env)
      [[ $1 == DEBIAN_FRONTEND=noninteractive && $2 == apt-get ]] ;;
    runuser)
      [[ $1 == -u && $2 == www-data && $3 == -- && $4 == redis-cli ]] || return 1
      printf 'PONG\n' ;;
    install|cp|mv|rm|sed|grep|chmod|ln|mkdir|mktemp)
      for arg in "$@"; do
        case $arg in
          /*) case $arg in "$tmp"/*|"$repo"/config/*) ;; *) echo "Unsafe root path: $arg" >&2; return 1 ;; esac ;;
        esac
      done
      command "$cmd" "$@" ;;
    *) echo "Unexpected root command: $cmd" >&2; return 1 ;;
  esac
}
prepare_certificate() {
  printf 'fake certificate\n' > "$1/$SERVER_NAME.pem"
  printf 'fake key\n' > "$1/$SERVER_NAME.key"
}
service_action() { :; }

capture_sql() {
  local password="ab\\'cd\\0\\."
  SQL="CREATE USER 'fake'@'localhost' IDENTIFIED BY $(sql_literal "$password");"
  run_sql "$SQL"
}
sql_binary() {
  capture_sql || return 1
  grep -Eq '^--binary-mode(=1)?$' "$tmp/sql.args" || {
    echo 'mariadb did not receive --binary-mode' >&2; return 1;
  }
}
sql_session_mode() {
  capture_sql || return 1
  grep -Eqi "^SET[[:space:]]+SESSION[[:space:]]+sql_mode[[:space:]]*=[[:space:]]*'NO_BACKSLASH_ESCAPES'[[:space:]]*;" "$tmp/sql.input" || {
    echo 'SQL input lacks session NO_BACKSLASH_ESCAPES' >&2; return 1;
  }
  grep -Fxq "$SQL" "$tmp/sql.input" || { echo 'Escaped password SQL missing' >&2; return 1; }
  [[ $(grep -m1 -Ein 'SET[[:space:]]+SESSION[[:space:]]+sql_mode' "$tmp/sql.input" | cut -d: -f1) -lt \
     $(grep -m1 -nF "$SQL" "$tmp/sql.input" | cut -d: -f1) ]]
}

setup_php() {
  local ver=${1:-8.5}
  INSTALL_NAME=server
  INSTALL_PHP_VERSION=("$ver")
  INSTALL_REDIS=N
  mkdir -p "$tmp/etc/php/$ver/fpm/pool.d" "$tmp/etc/php/$ver/fpm/conf.d" "$tmp/etc/php/$ver/fpm/overrides.d"
  printf '[global]\ninclude=/etc/php/%s/fpm/pool.d/*.conf\n' "$ver" > "$tmp/etc/php/$ver/fpm/php-fpm.conf"
  printf 'package php.ini sentinel\n' > "$tmp/etc/php/$ver/fpm/php.ini"
  printf '[www]\npackage default pool sentinel\n' > "$tmp/etc/php/$ver/fpm/pool.d/www.conf"
  printf '[pool-old1]\noriginal pool1 sentinel\n' > "$tmp/etc/php/$ver/fpm/pool.d/www-pool1.conf"
  printf '[pool-old2]\noriginal pool2 sentinel\n' > "$tmp/etc/php/$ver/fpm/pool.d/www-pool2.conf"
  printf '[custom]\ncustom pool sentinel\n' > "$tmp/etc/php/$ver/fpm/pool.d/custom.conf"
}
php_default_version() {
  [[ ${#INSTALL_PHP_VERSION[@]} == 1 && ${INSTALL_PHP_VERSION[0]} == 8.6 ]]
}
php_development_defaults() {
  setup_php
  INSTALL_NAME=localhost
  config_php || return 1
  grep -Fxq 'package php.ini sentinel' "$tmp/etc/php/8.5/fpm/php.ini" || return 1
  grep -Fxq 'package default pool sentinel' "$tmp/etc/php/8.5/fpm/pool.d/www.conf" || return 1
  [[ -f "$tmp/etc/php/8.5/fpm/conf.d/90-development.ini" ]] || return 1
  [[ ! -e "$tmp/etc/php/8.5/fpm/conf.d/90-production.ini" ]] || return 1
  grep -Fxq 'date.timezone = Asia/Jakarta' "$tmp/etc/php/8.5/fpm/conf.d/90-development.ini" || return 1
  grep -Fxq 'error_reporting = E_ALL' "$tmp/etc/php/8.5/fpm/conf.d/90-development.ini" || return 1
  grep -Fxq 'log_errors = On' "$tmp/etc/php/8.5/fpm/conf.d/90-development.ini" || return 1
  ! grep -Eq '^[[:space:]]*session\.use_strict_mode[[:space:]]*=' "$tmp/etc/php/8.5/fpm/conf.d/90-development.ini"
}
php_production_pools() {
  local sentinel file pool
  setup_php
  chmod 600 "$tmp/etc/php/8.5/fpm/pool.d/custom.conf"
  config_php || return 1
  grep -Fxq 'package php.ini sentinel' "$tmp/etc/php/8.5/fpm/php.ini" || return 1
  grep -Fxq 'custom pool sentinel' "$tmp/etc/php/8.5/fpm/pool.d/custom.conf" || return 1
  [[ $(stat -c '%a' "$tmp/etc/php/8.5/fpm/pool.d/custom.conf") == 600 ]] || return 1
  [[ ! -e "$tmp/etc/php/8.5/fpm/pool.d/www.conf" ]] || return 1
  grep -Fxq 'error_reporting = E_ALL & ~E_DEPRECATED' "$tmp/etc/php/8.5/fpm/conf.d/90-production.ini" || return 1
  grep -Fxq 'log_errors = On' "$tmp/etc/php/8.5/fpm/conf.d/90-production.ini" || return 1
  grep -Fq 'session.use_strict_mode = 1' "$tmp/etc/php/8.5/fpm/conf.d/90-production.ini" || return 1
  grep -Fq 'opcache.validate_timestamps = 1' "$tmp/etc/php/8.5/fpm/conf.d/90-production.ini" || return 1
  grep -Fq "include=$tmp/etc/php/8.5/fpm/overrides.d/*.conf" "$tmp/etc/php/8.5/fpm/php-fpm.conf" || return 1
  grep -Fxq 'log_level = error' "$tmp/etc/php/8.5/fpm/overrides.d/90-production.conf" || return 1
  grep -Fxq 'pm.status_path = /fpm-status' "$tmp/etc/php/8.5/fpm/pool.d/www-pool1.conf" || return 1
  grep -Fxq 'pm.status_path = /fpm-status' "$tmp/etc/php/8.5/fpm/pool.d/www-pool2.conf" || return 1
  grep -Fxq 'listen = /run/php/php8.5-fpm-pool1.sock' "$tmp/etc/php/8.5/fpm/pool.d/www-pool1.conf" || return 1
  grep -Fxq 'listen = /run/php/php8.5-fpm-pool2.sock' "$tmp/etc/php/8.5/fpm/pool.d/www-pool2.conf" || return 1
  grep -Fxq 'custom pool sentinel' "$tmp/etc/php/8.5/fpm/pool.d/custom.conf" || return 1
  for pool in www www-pool1 www-pool2; do
    case $pool in
      www) sentinel='package default pool sentinel' ;;
      www-pool1) sentinel='original pool1 sentinel' ;;
      www-pool2) sentinel='original pool2 sentinel' ;;
    esac
    file=$(grep -rlF "$sentinel" "$tmp/etc/php/8.5/fpm" || :)
    [[ -n $file ]] || { echo "Missing backup: $sentinel" >&2; return 1; }
    if [[ -f $tmp/etc/php/8.5/fpm/pool.d/$pool.conf ]] && grep -Fq "$sentinel" "$tmp/etc/php/8.5/fpm/pool.d/$pool.conf"; then
      echo "Displaced $pool pool still active" >&2; return 1
    fi
  done
  local backups_before backups_after
  backups_before=$(find "$tmp/etc/php/8.5/fpm" -maxdepth 1 -type d -name 'php-pools.*' | wc -l)
  config_php || return 1
  backups_after=$(find "$tmp/etc/php/8.5/fpm" -maxdepth 1 -type d -name 'php-pools.*' | wc -l)
  [[ $backups_before == "$backups_after" ]]
}
php_redis_sessions() {
  setup_php
  INSTALL_REDIS=Y
  config_php || return 1
  grep -Fxq 'php_admin_value[session.save_handler] = redis' "$tmp/etc/php/8.5/fpm/pool.d/www-pool1.conf" || return 1
  grep -Fxq 'php_admin_value[session.save_path] = "unix:///run/redis/redis-server.sock?persistent=1"' "$tmp/etc/php/8.5/fpm/pool.d/www-pool1.conf"
}
php_56_profile_compatibility() {
  setup_php 5.6
  config_php || return 1
  ! grep -Eq '^[[:space:]]*session\.cookie_samesite[[:space:]]*=' "$tmp/etc/php/5.6/fpm/conf.d/90-production.ini" || return 1
  grep -Fxq 'opcache.file_update_protection = 0' "$tmp/etc/php/5.6/fpm/conf.d/90-production.ini" || return 1
  grep -Fxq 'session.use_strict_mode = 1' "$tmp/etc/php/5.6/fpm/conf.d/90-production.ini"
}
php_81_uses_consensus_pools() {
  setup_php 8.1
  config_php || return 1
  grep -Fxq 'pm.start_servers = 5' "$tmp/etc/php/8.1/fpm/pool.d/www-pool1.conf" || return 1
  grep -Fxq 'pm.min_spare_servers = 3' "$tmp/etc/php/8.1/fpm/pool.d/www-pool1.conf" || return 1
  grep -Fxq 'pm.max_spare_servers = 10' "$tmp/etc/php/8.1/fpm/pool.d/www-pool1.conf" || return 1
  grep -Fxq 'pm.max_requests = 2000' "$tmp/etc/php/8.1/fpm/pool.d/www-pool1.conf"
}
php_profile_switch_restores_pools() {
  setup_php
  config_php || return 1
  INSTALL_NAME=localhost
  config_php || return 1
  grep -Fxq 'package default pool sentinel' "$tmp/etc/php/8.5/fpm/pool.d/www.conf" || return 1
  grep -Fxq 'original pool1 sentinel' "$tmp/etc/php/8.5/fpm/pool.d/www-pool1.conf" || return 1
  grep -Fxq 'original pool2 sentinel' "$tmp/etc/php/8.5/fpm/pool.d/www-pool2.conf" || return 1
  [[ ! -e "$tmp/etc/php/8.5/fpm/overrides.d/90-production.conf" ]] || return 1
  [[ ! -e "$tmp/etc/php/8.5/fpm/conf.d/90-production.ini" ]] || return 1
  ! grep -Fq 'overrides.d/*.conf' "$tmp/etc/php/8.5/fpm/php-fpm.conf"
}

php_86_selection() {
  local package
  INSTALL_PHP_VERSION=(8.6)
  validate_config || return 1
  package_plan
  for package in php8.6-cli php8.6-fpm php8.6-redis; do
    [[ " $(printf '%s ' "${PACKAGES[@]}")" == *" $package "* ]] || {
      echo "Missing package: $package" >&2; return 1;
    }
  done
}
php_86_config() {
  local socket
  setup_php 8.6
  INSTALL_NAME=$1
  INSTALL_PHP_VERSION=(8.6)
  INSTALL_REDIS=N
  config_php || return 1
  socket=/run/php/php8.6-fpm.sock
  if [[ $INSTALL_NAME == server ]]; then
    socket=/run/php/php8.6-fpm-pool1.sock
    grep -Fxq 'listen = /run/php/php8.6-fpm-pool2.sock' "$tmp/etc/php/8.6/fpm/pool.d/www-pool2.conf" || return 1
  fi
  [[ $(php_socket) == "$socket" ]] || return 1
  if [[ $INSTALL_NAME == localhost ]]; then
    [[ -f "$tmp/etc/php/8.6/fpm/pool.d/www.conf" ]] || return 1
  else
    grep -Fxq "listen = $socket" "$tmp/etc/php/8.6/fpm/pool.d/www-pool1.conf" || return 1
  fi
  grep -Fxq 'include=/etc/php/8.6/fpm/pool.d/*.conf' "$tmp/etc/php/8.6/fpm/php-fpm.conf"
}
php_86_localhost() { php_86_config localhost; }
php_86_server() { php_86_config server; }
php_nginx_upstreams() {
  local upstreams
  INSTALL_NAME=localhost
  INSTALL_PHP_VERSION=(7.4 8.3)
  upstreams=$(php_upstreams)
  grep -Fq 'upstream backend74 {' <<< "$upstreams" || return 1
  grep -Fq 'server unix:/run/php/php7.4-fpm.sock;' <<< "$upstreams" || return 1
  grep -Fq 'server unix:/run/php/php8.3-fpm.sock;' <<< "$upstreams" || return 1
  INSTALL_NAME=server
  upstreams=$(php_upstreams)
  grep -Fq 'server unix:/run/php/php7.4-fpm-pool1.sock weight=100' <<< "$upstreams" || return 1
  grep -Fq 'server unix:/run/php/php7.4-fpm-pool2.sock weight=100' <<< "$upstreams" || return 1
}
php_nginx_rejects_missing_version() {
  local site="$tmp/site.conf"
  printf 'fastcgi_pass backend74;\n' > "$site"
  INSTALL_PHP_VERSION=(8.3)
  ! validate_php_upstream_references "$site" 2>/dev/null
}
php_nginx_template_rendering() {
  local source="$tmp/site.template" rendered="$tmp/site.rendered" output
  printf '# before\n__PHP_UPSTREAMS__\n# after\n' > "$source"
  INSTALL_NAME=localhost
  INSTALL_PHP_VERSION=(8.3)
  output=$(php_upstreams)
  replace_php_upstreams "$source" "$rendered" "$output" || return 1
  grep -Fq 'upstream backend83 {' "$rendered" || return 1
  ! grep -Fq '__PHP_UPSTREAMS__' "$rendered" || return 1
  grep -Fxq '# before' "$rendered" && grep -Fxq '# after' "$rendered" || return 1
  if command -v nginx >/dev/null 2>&1; then
    local conf="$tmp/nginx-test.conf"
    {
      printf 'pid %s/nginx.pid;\nerror_log %s/nginx-error.log;\nevents { worker_connections 16; }\nhttp { access_log off;\n' "$tmp" "$tmp"
      cat "$rendered"
      printf 'server { listen 127.0.0.1:39173; location ~ \\\.php$ { fastcgi_pass backend83; } }\n}\n'
    } > "$conf"
    if ! nginx -t -p "$tmp" -c "$conf" >"$tmp/nginx-test.out" 2>&1; then
      cat "$tmp/nginx-test.out" >&2
      return 1
    fi
  fi
}

setup_apache() {
  INSTALL_NAME=$1
  SERVER_NAME=localhost
  [[ $INSTALL_NAME == server ]] && SERVER_NAME=example.com
  INSTALL_PHP=Y
  INSTALL_PHP_VERSION=(8.5)
  INSTALL_PHPMYADMIN=$2
  mkdir -p "$tmp/etc/apache2/sites-available" "$tmp/etc/apache2/conf-available" "$tmp/etc/apache2/conf-enabled"
  : > "$tmp/calls"
  config_apache
}
check_apache_socket() {
  local name=$1 expected site
  setup_apache "$name" N || return 1
  site="$tmp/etc/apache2/sites-available/$SERVER_NAME.conf"
  expected=$(php_socket)
  grep -Fq "$expected" "$site" || { echo "$name site missing FPM socket $expected" >&2; return 1; }
  if [[ $name == server ]] && grep -Eq '^a2enconf <php[0-9.]+-fpm>' "$tmp/calls"; then
    echo 'Global default FPM configuration can override the server pool' >&2
    return 1
  fi
}
apache_local_socket() { check_apache_socket localhost; }
apache_server_socket() { check_apache_socket server; }
apache_pma() {
  local site enabled conf found
  for enabled in N Y; do
    setup_apache localhost "$enabled" || return 1
    site="$tmp/etc/apache2/sites-available/$SERVER_NAME.conf"
    found=N
    if grep -Eiq '^[[:space:]]*Alias[[:space:]]+/pma([[:space:]]|/)' "$site"; then found=Y; fi
    for conf in "$tmp/etc/apache2/conf-enabled/"*.conf; do
      [[ -f $conf ]] && grep -Eiq '^[[:space:]]*Alias[[:space:]]+/pma([[:space:]]|/)' "$conf" && found=Y
    done
    # a2enconf is stubbed; check the config that would have been enabled.
    while IFS= read -r conf; do
      conf=${conf#<}; conf=${conf%>}; conf=${conf%.conf}
      [[ -f $tmp/etc/apache2/conf-available/$conf.conf ]] &&
        grep -Eiq '^[[:space:]]*Alias[[:space:]]+/pma([[:space:]]|/)' "$tmp/etc/apache2/conf-available/$conf.conf" && found=Y
    done < <(grep '^a2enconf ' "$tmp/calls" | cut -d' ' -f2)
    [[ $found == "$enabled" ]] || { echo "phpMyAdmin alias enabled=$found, expected=$enabled" >&2; return 1; }
  done
}

valid_roots() {
  local value bad=0
  for value in /var/www /srv/www-site_1; do
    (SERVER_ROOT=$value; validate_config >/dev/null 2>&1) || { echo "Rejected safe root: $value" >&2; return 1; }
  done
  for value in '/var/www space' $'/var/www\ttab' '/var/www;include' '/var/www{directive}' '/var/www#comment' '/var/www"quote'; do
    if (SERVER_ROOT=$value; validate_config >/dev/null 2>&1); then
      printf 'Accepted unsafe root: %q\n' "$value" >&2
      bad=1
    fi
  done
  ((bad == 0))
}

valid_multiple_aliases() {
  valid_aliases 'one.example.com two.example.com' || return 1
  ! valid_aliases 'one.example.com invalid'
}

redis_socket_config() {
  local initial=$1
  mkdir -p "$tmp/etc/redis"
  printf '%s\n' "$initial" > "$tmp/etc/redis/redis.conf"
  config_redis || return 1
  config_redis || return 1
  [[ $(grep -c '^unixsocket /run/redis/redis-server.sock$' "$tmp/etc/redis/redis.conf") == 1 ]] || return 1
  [[ $(grep -c '^unixsocketperm 770$' "$tmp/etc/redis/redis.conf") == 1 ]] || return 1
  INSTALL_NGINX=N INSTALL_APACHE=N INSTALL_PHP=N INSTALL_MARIADB=N INSTALL_REDIS=Y
  verify_services || return 1
  grep -Fq 'runuser <-u> <www-data> <--> <redis-cli> <-s> </run/redis/redis-server.sock> <ping>' "$tmp/calls"
}
redis_commented_socket() { redis_socket_config $'# unixsocket /run/redis.sock\n# unixsocketperm 700'; }
redis_missing_socket() { redis_socket_config '# no socket settings'; }

php_repository() {
  local distro=$1 codename=$2
  mkdir -p "$tmp/etc/apt/sources.list.d"
  printf 'ID=%s\nVERSION_CODENAME=%s\n' "$distro" "$codename" > "$tmp/etc/os-release"
  printf 'deb [signed-by=/usr/share/keyrings/deb.sury.org-php.gpg] https://packages.sury.org/php/ %s main\n' "$codename" > "$tmp/etc/apt/sources.list.d/php.list"
  if [[ $distro == ubuntu ]]; then
    : > "$tmp/etc/apt/sources.list.d/ondrej-ubuntu-php-$codename.list"
    mkdir -p "$tmp/bin"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/bin/add-apt-repository"
    chmod +x "$tmp/bin/add-apt-repository"
    PATH="$tmp/bin:$PATH"
  fi
  INSTALL_PHP=Y
  remove_old_php_ppa || return 1
  setup_php_repository || return 1
  local source="$tmp/etc/apt/sources.list.d/wsl2php.sources"
  grep -Fxq 'URIs: https://packages.sury.org/php/' "$source" || return 1
  grep -Fxq "Suites: $codename" "$source" || return 1
  grep -Fxq 'Signed-By: /usr/share/keyrings/debsuryorg-archive-keyring.gpg' "$source" || return 1
  [[ ! -e "$tmp/etc/apt/sources.list.d/php.list" ]] || return 1
  grep -Fq 'dpkg <-i>' "$tmp/calls" || return 1
  if [[ $distro == ubuntu ]]; then
    grep -Fq 'add-apt-repository <--remove> <--no-update> <-y> <ppa:ondrej/php>' "$tmp/calls" || return 1
  else
    ! grep -Fq 'add-apt-repository' "$tmp/calls"
  fi
}
php_repository_ubuntu() { php_repository ubuntu noble; }
php_repository_debian() { php_repository debian bookworm; }
php_repository_old_codename() {
  mkdir -p "$tmp/etc/apt/sources.list.d"
  printf 'ID=debian\nVERSION_CODENAME=bookworm\n' > "$tmp/etc/os-release"
  printf '%s\n' 'deb [signed-by=/usr/share/keyrings/deb.sury.org-php.gpg] https://packages.sury.org/php/ bullseye main' > "$tmp/etc/apt/sources.list.d/php.list"
  INSTALL_PHP=Y
  setup_php_repository || return 1
  [[ ! -e "$tmp/etc/apt/sources.list.d/php.list" ]]
}
php_repository_preserves_custom_source() {
  mkdir -p "$tmp/etc/apt/sources.list.d"
  printf 'ID=debian\nVERSION_CODENAME=bookworm\n' > "$tmp/etc/os-release"
  printf '%s\n' '# unrelated source' > "$tmp/etc/apt/sources.list.d/php.list"
  INSTALL_PHP=Y
  setup_php_repository || return 1
  grep -Fxq '# unrelated source' "$tmp/etc/apt/sources.list.d/php.list"
}
php_repository_preserves_destination() {
  mkdir -p "$tmp/etc/apt/sources.list.d"
  printf 'ID=debian\nVERSION_CODENAME=bookworm\n' > "$tmp/etc/os-release"
  printf '# custom source\n' > "$tmp/etc/apt/sources.list.d/wsl2php.sources"
  INSTALL_PHP=Y
  if (setup_php_repository); then return 1; fi
  grep -Fxq '# custom source' "$tmp/etc/apt/sources.list.d/wsl2php.sources"
}
php_ppa_removed_before_update() {
  mkdir -p "$tmp/etc/apt/sources.list.d" "$tmp/bin"
  printf 'ID=ubuntu\nVERSION_CODENAME=noble\n' > "$tmp/etc/os-release"
  : > "$tmp/etc/apt/sources.list.d/ondrej-ubuntu-php-noble.list"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/bin/add-apt-repository"
  chmod +x "$tmp/bin/add-apt-repository"
  PATH="$tmp/bin:$PATH"
  INSTALL_PHP=Y INSTALL_NGINX=N INSTALL_APACHE=N INSTALL_MARIADB=N INSTALL_REDIS=N
  INSTALL_PHPMYADMIN=N INSTALL_ADDONS=N
  SERVER_ROOT="$tmp/www" SERVER_APP=html
  load_env() { :; }; validate_config() { :; }; preflight() { :; }; show_plan() { :; }
  setup_php_repository() { :; }; package_plan() { PACKAGES=(); }
  install_user_tools() { :; }; install_composer() { :; }; install_phpmyadmin() { :; }
  config_php() { :; }; config_environment() { :; }; safe_source_private_restore() { :; }
  config_timezone() { :; }; enable_services() { :; }; verify_services() { :; }; ui_footer() { :; }
  main --yes || return 1
  local removal update
  removal=$(grep -nF 'add-apt-repository <--remove> <--no-update> <-y> <ppa:ondrej/php>' "$tmp/calls" | head -n1 | cut -d: -f1)
  update=$(grep -nF 'apt-get <update>' "$tmp/calls" | head -n1 | cut -d: -f1)
  [[ -n $removal && -n $update && $removal -lt $update ]]
}

failures=0
for test in php_default_version sql_binary sql_session_mode php_development_defaults php_production_pools php_redis_sessions php_56_profile_compatibility php_81_uses_consensus_pools php_profile_switch_restores_pools php_86_selection php_86_localhost php_86_server php_nginx_upstreams php_nginx_rejects_missing_version php_nginx_template_rendering apache_local_socket apache_server_socket apache_pma valid_roots valid_multiple_aliases redis_commented_socket redis_missing_socket php_repository_ubuntu php_repository_debian php_repository_old_codename php_repository_preserves_custom_source php_repository_preserves_destination php_ppa_removed_before_update; do
  # Fresh fixture per case; the allowlisted root can only operate inside it.
  rm -rf -- "$tmp/etc"
  mkdir -p "$tmp/etc"
  : > "$tmp/calls"
  if (TMP_DIR=""; "$test"); then
    printf 'PASS %s\n' "$test"
  else
    printf 'FAIL %s\n' "$test"
    failures=$((failures + 1))
  fi
done
printf '%s test(s) failed\n' "$failures"
((failures == 0))
