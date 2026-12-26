#!/usr/bin/env bash
#
# Turns a fresh copy of the production server into staging. bin/staging uploads
# this and runs it on the copy, as root:
#
#   prepare.sh configure IP                  everything up to a working port 80
#   prepare.sh certificate IP [--test-cert]  the certificate and the HTTPS site
#
# IP is the copy's own address. The script deletes certificates and Apache sites,
# so it refuses to run on any machine that doesn't have that address, or that has
# production's.

set -Eeuo pipefail # -E so that the ERR trap below works inside functions

readonly PRODUCTION_IP="66.228.36.37"
readonly DOMAIN="staging.askingtree.com"
readonly HOME_DIR="/home/ramseys"
readonly WEBROOT="/var/www/staging-acme"
readonly LOGINS="/etc/apache2/.htpasswd-staging"
readonly CHECK_USER="staging-check"

files="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly files

step() { printf '  - %s\n' "$*"; }
stop() { printf 'STOPPED: %s\n' "$*" >&2; exit 1; }

trap 'printf "STOPPED: line %s failed: %s\n" "$LINENO" "$BASH_COMMAND" >&2' ERR

check_machine() {
  local expected_ip="$1" addresses
  [[ $EUID -eq 0 ]] || stop "run this with sudo"
  addresses="$(ip -4 -o addr show | awk '{ sub("/.*", "", $4); print $4 }')"
  if grep -Fxq "$PRODUCTION_IP" <<< "$addresses"; then
    stop "this machine has production's address. Nothing was changed."
  fi
  if ! grep -Fxq "$expected_ip" <<< "$addresses"; then
    stop "this machine doesn't have the address $expected_ip. Nothing was changed."
  fi
}

allow_ssh_keys_only() {
  local settings setting
  step "Allowing SSH keys only"
  # sshd uses the first value it finds, so this has to sort before the other files
  cat > /etc/ssh/sshd_config.d/00-keys-only.conf <<'CONF'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
CONF
  sshd -t
  settings="$(sshd -T)"
  for setting in passwordauthentication kbdinteractiveauthentication permitrootlogin; do
    grep -Fxq "$setting no" <<< "$settings" || stop "SSH still has $setting on"
  done
  systemctl reload-or-restart ssh
}

set_hostname() {
  step "Changing the hostname to staging"
  sed -i "/^${PRODUCTION_IP//./\\.}[[:space:]]/d" /etc/hosts
  grep -Eq '^127\.0\.1\.1[[:space:]]+staging$' /etc/hosts || echo '127.0.1.1 staging' >> /etc/hosts
  hostnamectl set-hostname staging
}

stop_certificate_renewal() {
  step "Turning off production's certificate renewal"
  systemctl disable --now snap.certbot.renew.timer
  if systemctl is-active --quiet snap.certbot.renew.timer; then
    stop "the certificate renewal timer is still running"
  fi
}

remove_production_files() {
  local path
  step "Deleting production's Apache sites, certificates and leftover files"
  # not a2dissite: one of the sites links to a file outside sites-available
  find /etc/apache2/sites-enabled -mindepth 1 -delete

  # everything else in this directory stays, including options-ssl-apache.conf
  rm -rf /etc/letsencrypt/{live,archive,renewal,accounts,keys,csr}

  while IFS= read -r path || [[ -n "$path" ]]; do
    [[ -z "$path" || "$path" == \#* ]] && continue
    if [[ "$path" != "$HOME_DIR"/?* || "$path" == *..* ]]; then
      stop "files-to-delete lists '$path', which isn't inside $HOME_DIR"
    fi
    rm -rf -- "$path"
  done < "$files/files-to-delete"
}

# Every site Apache would serve has to be one of ours. This catches a site that's
# written directly in apache2.conf, too.
check_sites() {
  local sites others
  apache2ctl configtest
  sites="$(apache2ctl -S 2>&1 | grep -oE '\(/[^)]+:[0-9]+\)' || true)"
  [[ -n "$sites" ]] || stop "Apache lists no sites"
  others="$(grep -vE '^\(/etc/apache2/sites-enabled/staging(-ssl)?\.conf:[0-9]+\)$' <<< "$sites" || true)"
  if [[ -n "$others" ]]; then
    stop "Apache would also serve these sites: $others. If one is in apache2.conf, this backup is from before the Apache migration."
  fi
}

install_staging_site() {
  step "Installing the staging logins and Apache sites"
  a2enmod -q headers auth_basic authn_file authz_user rewrite ssl filter substitute

  install -o root -g www-data -m 640 "$files/htpasswd" "$LOGINS"
  # check_app adds a line to this file, so it has to end with a newline
  [[ -z "$(tail -c 1 "$LOGINS")" ]] || echo >> "$LOGINS"

  install -d -m 755 "$WEBROOT/.well-known/acme-challenge"
  echo ready > "$WEBROOT/.well-known/acme-challenge/ready"

  install -m 644 "$files/staging.conf" "$files/staging-ssl.conf" /etc/apache2/sites-available/
  a2ensite -q staging
}

configure() {
  step "Stopping Apache"
  systemctl stop apache2
  allow_ssh_keys_only
  set_hostname
  stop_certificate_renewal
  remove_production_files
  install_staging_site
  check_sites
  step "Starting Apache"
  systemctl start apache2
}

remove_check_login() { sed -i "/^$CHECK_USER:/d" "$LOGINS"; }

# Loads the home page through the password prompt, using a temporary login
check_app() {
  local password page status
  step "Loading the app (the first request can take a minute)"
  password="$(openssl rand -hex 16)"
  trap remove_check_login EXIT
  printf '%s:%s\n' "$CHECK_USER" "$(openssl passwd -apr1 -stdin <<< "$password")" >> "$LOGINS"
  # -k because a test certificate isn't trusted. bin/staging checks the real one.
  page="$(curl -sk -w '\n%{http_code}' --max-time 180 \
    --resolve "$DOMAIN:443:127.0.0.1" --config - "https://$DOMAIN/" \
    <<< "user = \"$CHECK_USER:$password\"" || true)"
  status="${page##*$'\n'}"
  [[ "$status" == 200 ]] || stop "the app answered $status instead of 200. See /var/log/apache2/ on the server."

  # only a warning, because staging still works without the label
  if [[ "$page" != *"<title>[STAGING] "* || "$page" != *"content: 'STAGING'"* ]]; then
    printf 'WARNING: the pages are missing their STAGING label. See staging-ssl.conf.\n' >&2
  fi
}

certificate() {
  local options=(--webroot -w "$WEBROOT" -d "$DOMAIN" --non-interactive --agree-tos)
  case "${1:-}" in
    "") ;;
    --test-cert) options+=(--test-cert) ;;
    *) stop "unknown option: $1" ;;
  esac

  step "Requesting a certificate for $DOMAIN"
  certbot certonly "${options[@]}"

  step "Turning on the HTTPS site"
  a2ensite -q staging-ssl
  check_sites
  systemctl reload apache2
  check_app
}

main() {
  local command="${1:-}" ip="${2:-}"
  [[ -n "$ip" ]] || stop "usage: prepare.sh configure|certificate IP [--test-cert]"
  check_machine "$ip"
  case "$command" in
    configure) configure ;;
    certificate) certificate "${3:-}" ;;
    *) stop "unknown command: $command" ;;
  esac
}

main "$@"
