# shellcheck shell=sh disable=SC2034,SC2154
# Prepares Zitadel for EVCore through its API. zitadel-setup of the Linux
# packages reads this file, and so does the service of the Homebrew formula. The
# caller sets these variables first:
#
#   evcore_settings   the settings file of EVCore
#   sign_in           the settings of the sign-in for the CSMS
#   keys              the folder with the file setup-token
#   answer            a temporary file
#   address           the host and the port of Zitadel
#   see_log           how to read the log of Zitadel

fail() {
  echo "evcore-setup: $*" >&2
  exit 1
}

# setting prints the value of one line of a settings file, without quotes.
setting() {
  sed -n "s/^$2=\"\{0,1\}\([^\"]*\)\"\{0,1\}\$/\1/p" "$1" 2>/dev/null | tail -n 1
}

random() { od -An -N"$1" -tx1 /dev/urandom | tr -d ' \n'; }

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
  call "$@" || fail "Zitadel refuses $1 $2. See: ${see_log}"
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

wait_until_ready() {
  # The first start creates the tables. The check of the API comes second: it
  # answers a little later.
  tries=180
  until ready /debug/ready && ready /management/v1/healthz; do
    tries=$((tries - 1))
    if [ "${tries}" -eq 0 ]; then
      fail "Zitadel does not answer yet. See: ${see_log}"
    fi
    sleep 1
  done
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

# prepare_admin gives the first user the name admin and the role admin.
prepare_admin() {
  # Zitadel adds a domain to the name of the first user.
  admin="$(admin_id STARTS_WITH)"
  unless_done PUT "/management/v1/users/${admin}/username" \
    '{"userName": "admin"}'
  unless_done POST "/management/v1/users/${admin}/grants" \
    "{\"projectId\": \"${project}\", \"roleKeys\": [\"admin\"]}"
}

# new_admin_password gives the user admin a new password, and prints it.
new_admin_password() {
  [ -s "${keys}/setup-token" ] || fail "run evcore-setup first"
  admin="$(admin_id EQUALS)"
  password="$(random 10)"
  must POST "/v2/users/${admin}/password" "{\"newPassword\": {
    \"password\": \"${password}\", \"changeRequired\": true}}" >/dev/null
  echo "${password}"
}

# sign_in_settings prints the settings of the sign-in for the CSMS.
sign_in_settings() {
  cat <<TEXT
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
}
