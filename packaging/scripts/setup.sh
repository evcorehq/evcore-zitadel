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

fail() {
  echo "evcore-setup: $*" >&2
  exit 1
}

# setting prints the value of one line of a settings file, without quotes.
setting() {
  sed -n "s/^$2=\"\{0,1\}\([^\"]*\)\"\{0,1\}\$/\1/p" "$1" 2>/dev/null | tail -n 1
}

random() { od -An -N"$1" -tx1 /dev/urandom | tr -d ' \n'; }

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

# read_address sets the parts of the address of EVCore in the browser.
read_address() {
  public="$(setting "${evcore_settings}" EVCORE_PUBLIC_URL)"
  : "${public:=http://localhost:8081}"
  authority="${public#*://}"
  case "${public}" in
    https://*) secure=true port=443 ;;
    http://*) secure=false port=80 ;;
    *) fail "EVCORE_PUBLIC_URL must start with http:// or https://" ;;
  esac
  host="${authority}"
  case "${authority}" in
    *]) ;;
    *:*) host="${authority%:*}" port="${authority##*:}" ;;
  esac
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

# call sends a request to Zitadel on this host: METHOD PATH [BODY]. It prints
# the answer. The token and the body go through a pipe, because other users see
# the arguments.
call() {
  body="${3:-}"
  status="$({
    printf 'header = "Authorization: Bearer %s"\n' "$(cat "${keys}/setup-token")"
    if [ -n "${body}" ]; then
      printf 'header = "Content-Type: application/json"\n'
      printf 'data = %s\n' "$(printf '%s' "${body}" | jq -c . | jq -Rs .)"
    fi
  } | curl --silent --show-error --max-time 60 --noproxy 127.0.0.1 --config - \
    --header "Host: ${authority}" --request "$1" \
    --output "${answer}" --write-out '%{http_code}' \
    "http://${address}$2")" || status=000
  cat "${answer}"
  case "${status}" in
    2*) ;;
    *) return 1 ;;
  esac
}

# must runs call, and stops when Zitadel refuses.
must() {
  call "$@" || fail "Zitadel refuses $1 $2. See: journalctl -u ${name}"
}

# unless_done runs call, and accepts that there is nothing to change.
unless_done() {
  result="$(call "$@")" && return
  case "$(printf '%s' "${result}" | jq -r '.code // empty' 2>/dev/null)" in
    # ALREADY_EXISTS and FAILED_PRECONDITION of gRPC.
    6 | 9) ;;
    *) fail "Zitadel refuses $1 $2: ${result}" ;;
  esac
}

ready() {
  curl --silent --fail --max-time 5 --noproxy 127.0.0.1 --output /dev/null \
    --header "Host: ${authority}" "http://${address}$1"
}

start_service() {
  systemctl daemon-reload
  systemctl enable --quiet "${name}.service" "${name}-firewall.service"
  systemctl restart "${name}.service" || fail \
    "Zitadel does not start. See: journalctl -u ${name}"
  wait_until_ready
}

wait_until_ready() {
  # The first start creates the tables. The check of the API comes second: it
  # answers a little later.
  tries=180
  until ready /debug/ready && ready /management/v1/healthz; do
    tries=$((tries - 1))
    if [ "${tries}" -eq 0 ]; then
      fail "Zitadel does not answer yet. See: journalctl -u ${name}"
    fi
    sleep 1
  done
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

# found prints the first id in the answer to a search for a name.
found() {
  result="$(must POST "$1/_search" "{\"queries\": [{\"nameQuery\": {
    \"name\": \"$2\", \"method\": \"TEXT_QUERY_METHOD_EQUALS\"}}]}")"
  printf '%s' "${result}" | jq -r '.result[0].id // empty'
}

# admin_id prints the id of the user admin. METHOD says how to compare the name.
admin_id() {
  result="$(must POST /v2/users "{\"queries\": [{\"userNameQuery\": {
    \"userName\": \"admin\", \"method\": \"TEXT_QUERY_METHOD_$1\"}}]}")"
  id="$(printf '%s' "${result}" | jq -r '.result[0].userId // empty')"
  [ -n "${id}" ] || fail "Zitadel has no user admin"
  echo "${id}"
}

# prepare_project creates the project EVCore with the roles of EVCore, and the
# CSMS as a program in it.
prepare_project() {
  projects=/management/v1/projects
  project="$(found "${projects}" EVCore)"

  if [ -z "${project}" ]; then
    result="$(must POST "${projects}" \
      '{"name": "EVCore", "projectRoleAssertion": true}')"
    project="$(printf '%s' "${result}" | jq -r .id)"
  fi

  for role in admin operator viewer; do
    unless_done POST "${projects}/${project}/roles" \
      "{\"roleKey\": \"${role}\", \"displayName\": \"${role}\"}"
  done

  apps="${projects}/${project}/apps"
  app="$(found "${apps}" csms)"
  # devMode allows an address without TLS.
  config="$(jq -nc --arg public "${public}" --argjson secure "${secure}" '{
    redirectUris: [$public + "/auth/csms/callback"],
    postLogoutRedirectUris: [$public + "/auth/csms/signed-out"],
    responseTypes: ["OIDC_RESPONSE_TYPE_CODE"],
    grantTypes: ["OIDC_GRANT_TYPE_AUTHORIZATION_CODE",
      "OIDC_GRANT_TYPE_REFRESH_TOKEN"],
    appType: "OIDC_APP_TYPE_WEB",
    authMethodType: "OIDC_AUTH_METHOD_TYPE_BASIC",
    accessTokenType: "OIDC_TOKEN_TYPE_JWT",
    accessTokenRoleAssertion: true,
    idTokenRoleAssertion: true,
    idTokenUserinfoAssertion: true,
    devMode: ($secure | not)
  }')"

  if [ -z "${app}" ]; then
    result="$(must POST "${apps}/oidc" \
      "$(printf '%s' "${config}" | jq -c '. + {name: "csms"}')")"
    client="$(printf '%s' "${result}" | jq -r .clientId)"
    secret="$(printf '%s' "${result}" | jq -r .clientSecret)"
    return
  fi

  unless_done PUT "${apps}/${app}/oidc_config" "${config}"
  result="$(must GET "${apps}/${app}")"
  client="$(printf '%s' "${result}" | jq -r .app.oidcConfig.clientId)"
  secret="$(setting "${sign_in}" EVCORE_OIDC_CLIENT_SECRET)"
  if [ -z "${secret}" ] \
    || [ "$(setting "${sign_in}" EVCORE_OIDC_CLIENT_ID)" != "${client}" ]; then
    result="$(must POST \
      "${apps}/${app}/oidc_config/_generate_client_secret" '{}')"
    secret="$(printf '%s' "${result}" | jq -r .clientSecret)"
  fi
}

write_sign_in() {
  (
    umask 077
    cat >"${sign_in}.new" <<TEXT
# Made by evcore-setup for the Zitadel of EVCore. Don't change it. To use
# another provider, set EVCORE_OIDC_ISSUER in ${evcore_settings}.
EVCORE_OIDC_ISSUER="${public}"
EVCORE_OIDC_CLIENT_ID="${client}"
EVCORE_OIDC_CLIENT_SECRET="${secret}"
EVCORE_OIDC_API_AUDIENCE="${project}"
EVCORE_OIDC_ROLES_CLAIM="urn:zitadel:iam:org:project:${project}:roles"
EVCORE_OIDC_SCOPES="openid profile offline_access"
EVCORE_OIDC_USERS_URL="${public}/ui/console/users"
# The CSMS forwards these pages, so the browser needs one address only.
EVCORE_OIDC_PROXY_ADDRESS="${address}"
EVCORE_OIDC_PROXY_PATHS="/.well-known/openid-configuration /oauth/v2/ /oidc/v1/ /ui/console /ui/login /assets/v1/ /idps/ /management/v1/ /admin/v1/ /auth/v1/ /v2/ /zitadel."
TEXT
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
    # Zitadel adds a domain to the name of the first user.
    admin="$(admin_id STARTS_WITH)"
    unless_done PUT "/management/v1/users/${admin}/username" \
      '{"userName": "admin"}'
    unless_done POST "/management/v1/users/${admin}/grants" \
      "{\"projectId\": \"${project}\", \"roleKeys\": [\"admin\"]}"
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
