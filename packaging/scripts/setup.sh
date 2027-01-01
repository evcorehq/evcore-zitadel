#!/bin/sh
# Prepares the Zitadel of EVCore. Only evcore-setup runs it, as root: run
# evcore-setup instead. Each run keeps what exists.
#
#   zitadel-setup uses-evcore-database   succeed when Zitadel needs the
#                                        PostgreSQL of EVCore
#   zitadel-setup database               create the database there
#   zitadel-setup start                  prepare and start Zitadel, and write
#                                        the settings of the sign-in for the
#                                        CSMS
#   zitadel-setup wait                   wait until Zitadel answers
#   zitadel-setup new-admin-password     give the user admin a new password
#
# When it makes a password, it prints that password, and nothing else, to the
# standard output.
set -eu

evcore_settings=/etc/evcore/evcore.env
settings=/etc/evcore-zitadel/zitadel.env
# What the CSMS reads before its own settings.
sign_in=/etc/evcore/sign-in.env
# The key of the secrets in the database, and the token of this script. They
# are next to the databases, because the data is of no use without them.
keys=/var/opt/evcore/zitadel
state=/var/lib/evcore-zitadel
# Zitadel writes the token of the first start here. The folder is its own, so
# root reads the file as the user of Zitadel: it can be a link to another file.
first_token="${state}/first-start/token"
# The first password of admin. The file is there from the first start until
# admin has a name and a role, so a setup that stops halfway can go on.
first_password="${keys}/first-password"
first_start=/run/evcore-zitadel-first-start.env
name=evcore-zitadel
address=127.0.0.1:8083
see_log="journalctl -u ${name}"

# shellcheck source=packaging/scripts/api.sh
. /usr/lib/evcore/zitadel-api

uses_evcore_database() {
  [ -z "$(setting "${settings}" ZITADEL_DATABASE_POSTGRES_DSN)" ] \
    && [ -z "$(setting "${settings}" ZITADEL_DATABASE_POSTGRES_HOST)" ]
}

query() {
  runuser -u evcore-postgres -- /usr/lib/evcore/postgresql psql \
    -h /run/evcore-postgresql -d postgres -XtAq -v ON_ERROR_STOP=1 -c "$1"
}

create_database() {
  if [ -z "$(query "SELECT 1 FROM pg_roles WHERE rolname = '${name}'")" ]; then
    query "CREATE ROLE \"${name}\" LOGIN"
  fi
  if [ -z "$(query "SELECT 1 FROM pg_database WHERE datname = '${name}'")" ]; then
    query "CREATE DATABASE \"${name}\" OWNER \"${name}\""
  fi
}

write_address() {
  install -d -m 0755 -o root -g root "${state}"
  cat >"${state}/address.env" <<TEXT
# Made by evcore-setup from EVCORE_PUBLIC_URL in ${evcore_settings}.
ZITADEL_EXTERNALDOMAIN="${host}"
ZITADEL_EXTERNALPORT="${port}"
ZITADEL_EXTERNALSECURE="${secure}"
TEXT
}

create_master_key() {
  install -d -m 0750 -o root -g "${name}" "${keys}"
  if [ ! -s "${keys}/masterkey" ]; then
    (umask 077 && random 16 >"${keys}/masterkey.new")
    chown "root:${name}" "${keys}/masterkey.new"
    chmod 0640 "${keys}/masterkey.new"
    mv "${keys}/masterkey.new" "${keys}/masterkey"
  fi
}

start_service() {
  systemctl daemon-reload
  systemctl enable --quiet "${name}.service" "${name}-firewall.service"
  systemctl restart "${name}.service" || fail \
    "Zitadel does not start. See: journalctl -u ${name}"
  wait_until_ready
}

# keep_token moves the token of the first start to the keys.
keep_token() {
  if [ -s "${first_token}" ]; then
    (umask 077 && runuser -u "${name}" -- cat "${first_token}" \
      >"${keys}/setup-token.new")
    mv "${keys}/setup-token.new" "${keys}/setup-token"
    rm "${first_token}"
  fi
  [ -s "${keys}/setup-token" ] || fail \
    "${keys}/setup-token is missing. Restore it from a backup"
}

write_sign_in() {
  (
    umask 077
    sign_in_settings >"${sign_in}.new"
  )
  chown root:evcore "${sign_in}.new"
  chmod 0640 "${sign_in}.new"
  mv "${sign_in}.new" "${sign_in}"
}

start() {
  write_address
  create_master_key
  if uses_evcore_database; then
    create_database
  fi

  if [ ! -e "${keys}/setup-token" ] && [ ! -e "${first_token}" ]; then
    echo "Preparing Zitadel. This takes up to a minute." >&2
    (
      umask 077
      [ -s "${first_password}" ] || random 10 >"${first_password}"
      echo "ZITADEL_FIRSTINSTANCE_ORG_HUMAN_PASSWORD=\"$(cat \
        "${first_password}")\"" >"${first_start}"
    )
  fi
  start_service
  rm -f "${first_start}"
  keep_token
  prepare_project

  password=
  if [ -s "${first_password}" ]; then
    password="$(cat "${first_password}")"
    prepare_admin
  fi
  write_sign_in
  rm -f "${first_password}"
  echo "${password}"
}

new_admin_password() {
  [ -s "${keys}/setup-token" ] || fail "run evcore-setup first"
  admin="$(admin_id EQUALS)"
  password="$(random 10)"
  must POST "/v2/users/${admin}/password" "{\"newPassword\": {
    \"password\": \"${password}\", \"changeRequired\": true}}" >/dev/null
  echo "${password}"
}

cd /
case "${1:-}" in
  uses-evcore-database)
    uses_evcore_database
    exit
    ;;
  database | start | wait | new-admin-password) ;;
  *) fail "run evcore-setup, not this program" ;;
esac

answer="$(mktemp)"
trap 'rm -f "${answer}"' EXIT
read_address

case "$1" in
  database) create_database ;;
  start) start ;;
  wait) wait_until_ready ;;
  new-admin-password) new_admin_password ;;
esac
