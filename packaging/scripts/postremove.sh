#!/bin/sh
# Runs after dpkg or rpm removed the files. The settings stay after a removal;
# "dpkg --purge" deletes them. The users stay, in the PostgreSQL of EVCore and
# in /var/opt/evcore/zitadel: only the operator can delete them.
set -eu

case "${1:-}" in
  remove | 0)
    if [ -d /run/systemd/system ]; then
      systemctl daemon-reload
    fi
    ;;
  purge) rm -rf /etc/evcore-zitadel /var/lib/evcore-zitadel ;;
esac
