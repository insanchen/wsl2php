# WSL2 PHP development stack

This project installs the software you need to run PHP websites on Ubuntu or
Debian. You can use it inside WSL2 on Windows or on a Linux machine.

The setup runs from one Bash script, `install.sh`. You choose which parts to
install, such as PHP, Nginx or Apache, MariaDB, and development tools.
You can save your choices in a local `.env` file.

## Before you start

You need Ubuntu or Debian, Bash 5 or newer, Git, and an internet connection.
Run the installer from your Linux terminal as your normal user. It asks for
your sudo password when it needs administrator access. Do not start it with
sudo.

The installer adds package repositories, installs software, writes system
configuration, and starts services. It also updates your shell files and the
system timezone. Back up existing settings before using it on a machine that
already hosts websites.

For an internet-facing server, review the settings and access rules before
running it. This script does not set up a firewall or manage certificate
renewal.

## Install

### Answer the setup questions

Clone the project and start the setup:

```bash
git clone https://github.com/insanchen/wsl2php.git
cd wsl2php
./install.sh --configure
```

The installer asks which web server and tools you want. After you save your
choices, it asks whether to continue with installation.

### Edit the settings yourself

Copy `.env.example` to `.env`, then edit it before running the installer.
Use `Y` to turn an option on and `N` to turn it off.

```bash
cp .env.example .env
# Edit .env with your preferred text editor (e.g., nano .env)
chmod 600 .env

# Optional: preview what will be installed
./install.sh --dry-run --yes

# Run the installation automatically
./install.sh --yes
```

`--yes` skips the installation confirmation. `--dry-run --yes` shows the
package list without installing anything, though it may still ask for sudo
access. Use `--configure` separately: it saves your choices to `.env`, even
when combined with `--dry-run`.

## What the software does

| Software | What you use it for |
|---|---|
| PHP and PHP-FPM | Run PHP code for your websites. You can install several PHP versions. |
| Nginx or Apache | Receive browser requests and serve your website. Choose one. |
| MariaDB | Store application data in a database. The supplied settings allow local connections only. |
| Redis | Cache data; production PHP-FPM can use Redis for sessions when enabled. The installer enables a Unix socket for local connections. |
| Node.js and npm | Run JavaScript tools and build website assets. Node.js LTS is installed through nvm for your user account; npm is updated to its latest release. |
| Composer | Install PHP packages for your projects. |
| uv | Install Python packages and manage Python tools. |
| phpMyAdmin | Manage databases from a browser. |
| Command-line tools | Add utilities such as jq, htop, tree, and pigz. |
| Oh My Zsh and Powerlevel10k | Change your shell and terminal prompt. This is optional. |

The built-in choices and `.env.example` differ:

| Setting | Without a `.env` file | After copying `.env.example` |
|---|---|---|
| PHP versions | 8.6 | 8.6 |
| Web server | Nginx | Nginx |
| MariaDB and Redis | On | On |
| Node.js, Composer, and command-line tools | On | On |
| phpMyAdmin | Off | On |
| uv | Off | On |
| Shell theme | Off | Off |

PHP 8.6 is the default. Add other supported versions to `INSTALL_PHP_VERSION`
or select them in the configuration wizard. PHP and its extensions come from the
[Sury repository](https://packages.sury.org/); package availability depends on
the distribution release and architecture. The installer removes the old
Ubuntu PHP PPA when it finds the source files created by earlier installer
versions. If you added that PPA elsewhere, remove it separately to avoid
competing sources.

Review the PHP version list before installing. PHP 7.4 is no longer supported
upstream; keep it only if an older project needs it.

## Change the settings

The `.env` file contains your installation choices and any database passwords
you set. Keep it private. Git ignores it.

- Choose one web server. Nginx and Apache both use ports 80 and 443. The installer rejects a selection that enables both; it does not stop an existing web server for you.
- `SERVER_NAME` is `localhost` for local use, or a full domain name for a server.
- `SERVER_ROOT` and `SERVER_APP` set your website folder. With the built-in values, it is `/var/www/html`.
- `SERVER_ROOT` must be an absolute path using only letters, digits, `/`, `.`, `_`, and `-`. Spaces are not accepted.
- `SERVER_TZ` sets the machine timezone; PHP-FPM uses it for both development and production PHP's `date.timezone`. Development otherwise keeps package defaults, with `E_ALL` reporting and PHP error logging enabled. The initial value is `Asia/Jakarta`.
- List databases with `INSTALL_DB_NAMES="app1 app2"`. Set `INSTALL_DB_USER` and `INSTALL_DB_PASSWORD` to create a local account for them. Leave the database fields blank if you do not want the installer to create databases.
- `INSTALL_DB_POWER_USER` and `INSTALL_DB_POWER_PASS` create an optional local administrator account with access to all databases. Leave them blank unless you need it.

Database accounts created by the installer can connect from `localhost` only.
Changing a configured password does not rotate an existing database account's
password; update it separately and coordinate the change with applications.

## Open your website

For local use, open `https://localhost` after installation. The installer
creates a self-signed certificate if no certificate is supplied. Your browser
will warn that it does not trust a self-signed certificate.

For a domain name, you need to supply an SSL certificate and key before
installing. The installer does not obtain them for you.

When enabled, phpMyAdmin is available at `/phpmyadmin` with Nginx, or `/pma`
with Apache.

## Run the installer again

You can run `./install.sh` again to apply your choices, but it replaces the
system settings and shell files it manages. Back up your changes first.

The installer leaves the package `php.ini` and PHP-FPM pool defaults in place for
`localhost` (development), and installs only the `90-development.ini` profile.
For production, it installs `90-production.ini`, two managed pool definitions,
and a small PHP-FPM global override. The package `php-fpm.conf` is retained and
gets a managed include for the global override. Other custom pool files are left
alone. Before replacing `www.conf`, `www-pool1.conf`, or `www-pool2.conf`, the
installer saves existing files under `/etc/php/<version>/fpm/php-pools.XXXXXX/`.
These copies sit outside the active pool directory.

For a new install, this leaves the package `php.ini` and development pool defaults
in place. If a machine was already configured by the older full-file-copy
installer, this refactor does not automatically restore its previous package
files; back up and restore those once before expecting development to match fresh
package defaults.

The production profile uses the settings in `config/php/90-production.ini`.
Development inherits package defaults except for `date.timezone`, `error_reporting`
and `log_errors`. It deliberately leaves `display_errors` to package defaults.

Nginx private site files may route individual applications to specific PHP
versions. The installer generates upstreams only for selected versions and
stops before installation if a routed version is missing from
`INSTALL_PHP_VERSION`.

On a server with a domain name, PHP disables these functions:
`disable_functions = exec,passthru,shell_exec,system,proc_open,popen`.
Applications that need them may need different settings.
Production enables error logging, reports all errors except deprecations, and
uses OPcache timestamp checks and strict session mode. Legacy applications with
custom session handlers may need changes for strict mode.
The supplied Nginx configuration denies hidden files and directories, except
for `/.well-known/acme-challenge/`. Nginx permits request bodies up to 64 MB;
production PHP limits each uploaded file to 50 MB and the total POST body to 64 MB.

For each installed PHP version, measure PHP-FPM worker memory under your
workload. Size all active pools together against the memory available after
accounting for the database and other services.

The `aptclear`, `logclear`, `tmpclear`, and `allclear` shell helpers can delete
shared temporary files, package data, logs, or shell history. Review their
definitions before running them.

The installer checks the Composer installer and phpMyAdmin archive against
their expected checksums. Before finishing, it checks the enabled web server
configuration, PHP-FPM configuration, and database and cache connections.
These checks do not test your website or every setting on the machine.

## Run the tests

The tests use temporary files and fake system commands. Set `TMPDIR` to choose
a temporary folder. They do not install packages, connect to a real database,
or change system services.
PHP and Nginx runtime checks are skipped when their required programs are unavailable.

```bash
(
  set -e
  for test in tests/test_*.sh; do
    bash "$test"
  done
)
```

Passing tests do not prove that a full installation will work on your machine.
