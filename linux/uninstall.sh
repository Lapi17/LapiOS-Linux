#!/usr/bin/env bash
APP_DIR=/opt/kanos; DATA_DIR=/var/lib/kanos; SERVICE=kanos
# KanOS removal – execute: sudo bash $APP_DIR/uninstall.sh [--purge] (or: sudo kanos uninstall)
#   --purge clears settings, users, history, and the trash ($DATA_DIR)
# The Docker containers, installed applications and data folders (e.g. /DATA) are not deleted.
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "Run as root: sudo bash uninstall.sh"; exit 1; }

systemctl disable --now $SERVICE >/dev/null 2>&1 || true
rm -f /etc/systemd/system/$SERVICE.service /usr/local/bin/kanos
for n in lapios novaos; do if [ -L "/usr/local/bin/$n" ]; then rm -f "/usr/local/bin/$n"; fi; done
systemctl daemon-reload
rm -rf $APP_DIR
echo "KanOS removed."

if [ "${1:-}" = "--purge" ]; then
  echo "Warning: compose files in $DATA_DIR/apps directory will also be deleted;"
  echo "running containers continue to run, but cannot be managed from the interface."
  # Mounts to cloud storage use $DATA_DIR/rclone.conf – these will also cease
  for u in /etc/systemd/system/kanos-cloud-*.service; do
    [ -e "$u" ] || continue
    systemctl disable --now "$(basename "$u")" >/dev/null 2>&1 || true
    rm -f "$u"
  done
  systemctl daemon-reload
  rm -rf /var/cache/kanos-rclone /var/cache/lapios-rclone
  rm -rf $DATA_DIR /etc/kanos
  for l in homepanel novaos lapios; do if [ -L "/var/lib/$l" ]; then rm -f "/var/lib/$l"; fi; done
  echo "Settings reset."
else
  echo "The settings were saved here: $DATA_DIR (full purge: --purge)"
fi
