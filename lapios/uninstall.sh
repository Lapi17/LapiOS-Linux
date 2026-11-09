#!/usr/bin/env bash
APP_DIR=/opt/lapios; DATA_DIR=/var/lib/lapios; SERVICE=lapios
if [ -f /etc/systemd/system/novaos.service ]; then APP_DIR=/opt/novaos; DATA_DIR=/var/lib/novaos; SERVICE=novaos; fi
# LapiOS removal – execute: sudo bash $APP_DIR/uninstall.sh [--purge] (or: sudo lapios uninstall)
#   --purge clears settings, users, history, and the trash ($DATA_DIR)
# The Docker containers, installed applications and data folders (e.g. /DATA) are not deleted.
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "Run as root: sudo bash uninstall.sh"; exit 1; }

systemctl disable --now $SERVICE >/dev/null 2>&1 || true
rm -f /etc/systemd/system/$SERVICE.service /usr/local/bin/lapios
systemctl daemon-reload
rm -rf $APP_DIR
echo "LapiOS removed."

if [ "${1:-}" = "--purge" ]; then
  echo "Warning: compose files in $DATA_DIR/apps directory will also be deleted;"
  echo "running containers continue to run, but cannot be managed from the interface."
  # Mounts to cloud storage use $DATA_DIR/rclone.conf – these will also cease
  for u in /etc/systemd/system/novaos-cloud-*.service; do
    [ -e "$u" ] || continue
    systemctl disable --now "$(basename "$u")" >/dev/null 2>&1 || true
    rm -f "$u"
  done
  systemctl daemon-reload
  rm -rf /var/cache/lapios-rclone
  rm -rf $DATA_DIR /etc/lapios
  [ -L /var/lib/homepanel ] && rm -f /var/lib/homepanel
  echo "Settings reset."
else
  echo "The settings were saved here: $DATA_DIR (full purge: --purge)"
fi
