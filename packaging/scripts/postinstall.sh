#!/bin/sh
# Runs after dpkg or rpm unpacks the package, on an install and an upgrade.
set -eu

# dpkg also calls this script to undo a failed removal or upgrade.
case "${1:-}" in
  abort-*) exit 0 ;;
esac

# This file tells an upgrade from an install. The removal deletes it.
installed=/var/lib/evcore-zitadel/installed

# A user of its own, so that no other service reads the passwords.
if ! getent passwd evcore-zitadel >/dev/null; then
  useradd --system --user-group --no-create-home --home-dir /nonexistent \
    --shell /usr/sbin/nologin evcore-zitadel
fi

# The SELinux module of the package evcore has the labels of the programs.
if command -v restorecon >/dev/null; then
  restorecon -R /usr/lib/evcore
fi

if [ -e "${installed}" ]; then
  if [ -d /run/systemd/system ]; then
    systemctl daemon-reload
    systemctl try-restart evcore-zitadel.service
  fi
  exit 0
fi

install -d -m 0700 -o evcore-zitadel -g evcore-zitadel "${installed%/*}"
: >"${installed}"

# A service that does not start is not a failed install: evcore-setup says
# what to do next.
evcore-setup || true
