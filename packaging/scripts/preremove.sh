#!/bin/sh
# Runs before dpkg or rpm removes the files. dpkg passes "remove" and rpm
# passes 0 for a removal. An upgrade does nothing here.
set -eu

case "${1:-}" in
  remove | 0)
    if [ -d /run/systemd/system ]; then
      systemctl disable --quiet --now evcore-zitadel.service \
        evcore-zitadel-firewall.service
    fi
    # The CSMS then has no sign-in, and its page says so.
    if [ -e /etc/evcore/sign-in.env ]; then
      rm /etc/evcore/sign-in.env
      if [ -d /run/systemd/system ]; then
        systemctl try-restart evcore-csms.service
      fi
    fi
    rm -f /var/lib/evcore-zitadel/installed
    ;;
esac
