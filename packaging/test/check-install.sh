#!/usr/bin/env bash
# Installs, upgrades and removes the package on this host, next to evcore, and
# signs users in. test-package.sh runs it in a container: it deletes the
# settings of EVCore, so never run it on a host you need.
#
# usage: check-install.sh <evcore package file> <evcore-zitadel package file>
set -euo pipefail

evcore="$1"
package="$2"
settings=/etc/evcore/evcore.env
sign_in=/etc/evcore/sign-in.env
keys=/var/opt/evcore/zitadel
site=http://localhost:8081

case "${package}" in
  *.deb)
    export DEBIAN_FRONTEND=noninteractive
    install_packages() { apt-get install -y "$@"; }
    upgrade_package() { apt-get install -y --reinstall "${package}"; }
    remove_package() { dpkg -r evcore-zitadel; }
    ;;
  *.rpm)
    install_packages() { dnf install -y "$@"; }
    upgrade_package() { dnf reinstall -y "${package}"; }
    remove_package() { rpm -e evcore-zitadel; }
    ;;
  *)
    echo "unknown package: ${package}" >&2
    exit 2
    ;;
esac

step() { echo "--- $*"; }

fail() {
  echo "FAILED: $*" >&2
  journalctl --no-pager -n 60 -u evcore-zitadel -u evcore-csms >&2 || true
  exit 1
}

equal() { [[ "$2" == "$3" ]] || fail "$1: got '$2', want '$3'"; }

status_of() { curl --silent --output /dev/null --write-out '%{http_code}' "$@"; }

runs() { systemctl is-active --quiet "$1.service"; }

services_run() {
  for service in evcore-postgresql evcore-ocpp evcore-csms evcore-zitadel; do
    runs "${service}" || fail "${service} does not run"
  done
}

value() { sed -n "s/^$1=\"\(.*\)\"$/\1/p" "${sign_in}"; }

# first_password prints the password in the output of evcore-setup. apt gives
# the scripts a terminal, which adds a carriage return to each line.
first_password() { tr -d '\r' <"$1" | sed -n '/as the user admin/{n;s/^ *//p}'; }

# submit sends the form of the page in page, with more fields, and loads the
# next page there.
page=/tmp/page.html
jar=/tmp/jar
submit() {
  local action fields=() name value
  action="$(sed -n 's/.*<form[^>]* action="\([^"]*\)".*/\1/p' "${page}" | head -n 1)"
  [[ -n "${action}" ]] || return 1
  while IFS=$'\t' read -r name value; do
    fields+=(--data-urlencode "${name}=${value}")
  done < <(tr '\n' ' ' <"${page}" | grep -o '<input[^>]*type="hidden"[^>]*>' \
    | sed -n 's/.*name="\([^"]*\)".*value="\([^"]*\)".*/\1\t\2/p')
  while [[ $# -gt 0 ]]; do
    fields+=(--data-urlencode "$1")
    shift
  done
  curl --silent --location --cookie "${jar}" --cookie-jar "${jar}" \
    --output "${page}" "${fields[@]}" "${site}${action#"${site}"}"
}

# signs_in signs a user in, and prints what the web site knows about them:
# signs_in NAME PASSWORD [NEW PASSWORD]
signs_in() {
  rm -f "${jar}"
  curl --silent --location --cookie-jar "${jar}" --cookie "${jar}" \
    --output "${page}" "${site}/auth/csms/sign-in"
  submit "loginName=$1" || fail "no page for the name"
  submit "password=$2" || fail "no page for the password"
  if [[ -n "${3:-}" ]]; then
    submit "change-old-password=$2" "change-new-password=$3" \
      "change-password-confirmation=$3" || fail "no page for a new password"
    # The page that says that the password changed.
    submit || true
  fi
  curl --silent --cookie "${jar}" "${site}/api/me"
}

# is_user checks the answer of signs_in: LABEL ANSWER NAME PERMISSION
is_user() {
  jq -e --arg name "$3" --arg one "$4" \
    '.name == $name and any(.grants[].permissions[]; . == $one)' \
    <<<"$2" >/dev/null || fail "$1: got '$2'"
}

# manage calls the API of Zitadel through the web site, as an administrator.
manage() {
  curl --silent --show-error --fail-with-body --request "$1" \
    --header "Authorization: Bearer $(cat "${keys}/setup-token")" \
    --header 'Content-Type: application/json' --data "${3:-{\}}" "${site}$2" \
    || fail "$1 $2"
}

step "install next to evcore"
install_packages "${evcore}" "${package}" | tee /tmp/install.log
services_run
equal "mode of the settings of the sign-in" \
  "$(stat -c '%a %U %G' "${sign_in}")" "640 root evcore"
equal "mode of the master key" \
  "$(stat -c '%a %U %G' "${keys}/masterkey")" "640 root evcore-zitadel"
equal "mode of the token of the setup" \
  "$(stat -c '%a %U %G' "${keys}/setup-token")" "600 root root"
equal "owner of the folder that the setup writes to" \
  "$(stat -c '%a %U %G' /var/lib/evcore-zitadel)" "755 root root"
[[ ! -e /run/evcore-zitadel-first-start.env ]] \
  || fail "the first password stays in a file"
[[ ! -e "${keys}/first-password" ]] || fail "the first password stays in a file"

step "only this host reaches Zitadel"
equal "the port on this host" "$(status_of -H 'Host: localhost:8081' \
  http://127.0.0.1:8083/debug/healthz)" 200
# The kernel sends this over the loopback interface too, so another network
# namespace is the other host.
ip netns add other
ip link add here type veth peer name there netns other
ip address add 198.51.100.1/24 dev here
ip link set here up
ip -n other address add 198.51.100.2/24 dev there
ip -n other link set there up
ip netns exec other timeout 3 bash -c 'exec 3<>/dev/tcp/198.51.100.1/9000' \
  || fail "another host does not reach the gateway"
port_is_closed() {
  ip netns exec other timeout 3 bash -c 'exec 3<>/dev/tcp/198.51.100.1/8083' \
    2>/dev/null && fail "$1: another host reaches Zitadel without the web site"
  return 0
}
port_is_closed "after the install"
# Both delete every rule of the host.
for action in restart reload; do
  systemctl "${action}" nftables
  # systemctl does not wait for the units that follow.
  for _ in $(seq 10); do
    nft list table inet evcore_zitadel >/dev/null 2>&1 && break
    sleep 1
  done
  port_is_closed "after a ${action} of nftables"
done
ip netns delete other
equal "the metrics through the web site" "$(status_of "${site}/debug/metrics")" 404
equal "the console" "$(status_of --location "${site}/ui/console/users")" 200

step "the database"
runuser -u evcore -- /usr/lib/evcore/postgresql psql \
  -h /run/evcore-postgresql evcore-zitadel -c 'SELECT 1' >/dev/null 2>&1 \
  && fail "the CSMS can read the database of Zitadel"

step "sign in"
rm -f "${jar}"
curl --silent --location --cookie-jar "${jar}" --cookie "${jar}" \
  --output "${page}" "${site}/auth/csms/sign-in"
grep -q 'name="loginName"' "${page}" || fail "no page for the name"
grep -qi 'register' "${page}" && fail "a visitor can make an account"
first="$(first_password /tmp/install.log)"
equal "a wrong password" "$(signs_in admin wrong)" null
equal "the first password without a new one" "$(signs_in admin "${first}")" null
is_user "the first sign-in" \
  "$(signs_in admin "${first}" a-second-long-password)" admin roles.write
is_user "the second sign-in" \
  "$(signs_in admin a-second-long-password)" admin roles.write
equal "the page with the users" "$(curl --silent --cookie "${jar}" \
  "${site}/api/me" | jq -r .usersUrl)" "${site}/ui/console/users"

step "a new password for the admin"
evcore-setup new-admin-password | tee /tmp/password.log
is_user "the sign-in after it" "$(signs_in admin \
  "$(first_password /tmp/password.log)" a-third-long-password)" admin roles.write

step "a user with a role"
project="$(value EVCORE_OIDC_API_AUDIENCE)"
eva="$(manage POST /v2/users/human '{"username": "eva",
  "profile": {"givenName": "Eva", "familyName": "Ruiz"},
  "email": {"email": "eva@example.org", "isVerified": true},
  "password": {"password": "the-password-of-eva"}}' | jq -r .userId)"
give_role() {
  manage POST "/management/v1/users/$1/grants" \
    "{\"projectId\": \"${project}\", \"roleKeys\": [\"$2\"]}" >/dev/null
}
give_role "${eva}" viewer
found="$(signs_in eva the-password-of-eva)"
is_user "a viewer" "${found}" eva audit.read
grep -q '\.write' <<<"${found}" && fail "a viewer may change something"

step "a program"
billing="$(manage POST /management/v1/users/machine '{"userName": "billing",
  "name": "billing", "accessTokenType": "ACCESS_TOKEN_TYPE_JWT"}' | jq -r .userId)"
give_role "${billing}" operator
secret="$(manage PUT "/management/v1/users/${billing}/secret" | jq -r .clientSecret)"
scope="openid urn:zitadel:iam:org:project:id:${project}:aud"
scope+=" urn:zitadel:iam:org:projects:roles"
token="$(curl --silent -u "billing:${secret}" -d grant_type=client_credentials \
  --data-urlencode "scope=${scope}" "${site}/oauth/v2/token" \
  | jq -r .access_token)"
equal "a call of a program" "$(status_of -H "Authorization: Bearer ${token}" \
  -X PUT "${site}/api/v1/tokens/CARD-1" -d '{"holder": "Ana"}')" 200

step "the setup again changes nothing"
before="$(cat "${sign_in}")"
evcore-setup | tee /tmp/again.log
equal "the settings of the sign-in" "$(cat "${sign_in}")" "${before}"
equal "a password in the output" "$(first_password /tmp/again.log)" ""
is_user "the sign-in" "$(signs_in admin a-third-long-password)" admin roles.write

step "another address"
cp -p "${settings}" /root/evcore.env
sed -i 's|^EVCORE_PUBLIC_URL=.*|EVCORE_PUBLIC_URL="http://127.0.0.1:8081"|' \
  "${settings}"
evcore-setup
site=http://127.0.0.1:8081
is_user "the sign-in there" \
  "$(signs_in admin a-third-long-password)" admin roles.write
site=http://localhost:8081
cp -p /root/evcore.env "${settings}"
evcore-setup
is_user "the sign-in at the first address" \
  "$(signs_in admin a-third-long-password)" admin roles.write

step "back up, and move the data to a new database"
runuser_postgresql() {
  (cd / && runuser -u evcore-postgres -- /usr/lib/evcore/postgresql "$@")
}
socket=/run/evcore-postgresql
data="/var/opt/evcore/postgresql/$(/usr/lib/evcore/postgresql version)"
systemctl stop evcore.target 'evcore-*'
systemctl start evcore-postgresql
for name in evcore evcore-zitadel; do
  runuser_postgresql pg_dump -h "${socket}" "${name}" >"/tmp/${name}.sql"
done
systemctl stop evcore-postgresql
mv "${data}" /var/opt/evcore/old
evcore-setup database
for name in evcore evcore-zitadel; do
  for sql in "DROP DATABASE \"${name}\"" \
    "CREATE DATABASE \"${name}\" OWNER \"${name}\""; do
    runuser_postgresql psql -h "${socket}" postgres -c "${sql}"
  done
  runuser_postgresql psql -h "${socket}" -v ON_ERROR_STOP=1 "${name}" \
    <"/tmp/${name}.sql" >/dev/null
done
systemctl start evcore.target
/usr/lib/evcore/zitadel-setup wait
services_run
is_user "the sign-in with the moved data" \
  "$(signs_in admin a-third-long-password)" admin roles.write

step "another provider"
cat >>"${settings}" <<'TEXT'
EVCORE_OIDC_ISSUER="https://provider.example"
EVCORE_OIDC_CLIENT_SECRET="secret"
TEXT
evcore-setup
runs evcore-zitadel && fail "Zitadel still runs"
[[ ! -e "${sign_in}" ]] || fail "the settings of Zitadel are still there"
equal "the pages of Zitadel" "$(status_of "${site}/ui/console")" 404
cp -p /root/evcore.env "${settings}"
evcore-setup
services_run
is_user "the sign-in with a new secret" \
  "$(signs_in admin a-third-long-password)" admin roles.write

step "upgrade"
pid="$(systemctl show --property MainPID --value evcore-zitadel.service)"
upgrade_package
services_run
[[ "$(systemctl show --property MainPID --value evcore-zitadel.service)" \
  != "${pid}" ]] || fail "the upgrade did not restart Zitadel"
/usr/lib/evcore/zitadel-setup wait
is_user "the sign-in after an upgrade" \
  "$(signs_in admin a-third-long-password)" admin roles.write

step "remove"
remove_package
runs evcore-zitadel && fail "Zitadel runs"
runs evcore-csms || fail "the CSMS does not run without Zitadel"
grep -q evcore-zitadel <<<"$(curl --silent "${site}/auth/csms/sign-in")" \
  || fail "the web site does not say that the sign-in is gone"
nft list table inet evcore_zitadel >/dev/null 2>&1 \
  && fail "the rules of the firewall stay"

if [[ "${package}" == *.deb ]]; then
  step "purge"
  dpkg --purge evcore-zitadel
  [[ ! -e /etc/evcore-zitadel ]] || fail "the purge left the settings"
  [[ -s "${keys}/masterkey" ]] || fail "the purge deleted the master key"
fi

step "install again: the users are still there"
install_packages "${package}"
services_run
is_user "the sign-in after a new install" \
  "$(signs_in admin a-third-long-password)" admin roles.write

step "a first setup that stops halfway"
systemctl stop evcore-zitadel
rm -r "${keys}" "${sign_in}"
runuser -u evcore-postgres -- /usr/lib/evcore/postgresql psql \
  -h /run/evcore-postgresql -d postgres -c 'DROP DATABASE "evcore-zitadel"'
# This curl stands for a Zitadel that fails after its first start.
mkdir /root/broken
cat >/root/broken/curl <<'TEXT'
#!/bin/sh
case "$*" in *"/management/v1/projects"*) exit 7 ;; esac
exec /usr/bin/curl "$@"
TEXT
chmod +x /root/broken/curl
PATH="/root/broken:${PATH}" evcore-setup || true
[[ -s "${keys}/setup-token" && ! -e "${sign_in}" ]] \
  || fail "the setup did not stop halfway"
evcore-setup | tee /tmp/halfway.log
is_user "the sign-in after it" "$(signs_in admin \
  "$(first_password /tmp/halfway.log)" a-fourth-long-password)" admin roles.write

echo "passed: ${package}"
