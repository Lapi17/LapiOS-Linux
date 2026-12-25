#!/usr/bin/env bash
# LapiOS installer / updater – run: sudo bash install.sh
# Optional environment variables:
#   LAPIOS_PORT=80 is the web interface port (default: 80, remains the previous port during updates)
#   INSTALL_DOCKER=1|0 Docker installation without questions (1) or skipping (0)
#   SKIP_SELFTEST=1 skips the end-user self-test (a quick update skips it unless SELFTEST=1)
#   FULL=1 complete reinstallation even if LapiOS is already installed (otherwise: quick update of the files)
#   FORCE=1 even if a port is in use
set -euo pipefail

APP_DIR=/opt/lapios
DATA_DIR=/var/lib/lapios
SERVICE=lapios
UNIT=/etc/systemd/system/$SERVICE.service
SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

c_ok=$'\e[32m'; c_err=$'\e[31m'; c_warn=$'\e[33m'; c_info=$'\e[36m'; c_b=$'\e[1m'; c_0=$'\e[0m'
step() { echo; echo "${c_info}==>${c_0} ${c_b}$*${c_0}"; }
ok()   { echo "  ${c_ok}✔${c_0} $*"; }
warn() { echo "  ${c_warn}!${c_0} $*"; }
die()  { echo; echo "${c_err}ERROR:${c_0} $*" >&2; exit 1; }

[ "$(uname -s)" = "Linux" ] || die "LapiOS only runs on Linux."
[ "$(id -u)" -eq 0 ] || die "Run as root: sudo bash install.sh"
command -v systemctl >/dev/null || die "The installer requires systemd."
[ -f "$SRC_DIR/app/main.py" ] && [ -d "$SRC_DIR/web" ] || die "Run the installer from the LapiOS directory (missing app/ or web/ folder)."

# Update will keep the previous port if no other is specified
PREV_PORT=""
if [ -f "$UNIT" ]; then PREV_PORT="$(sed -n 's/^Environment=LAPIOS_PORT=\([0-9]*\)$/\1/p' "$UNIT" | head -n1)"; fi
if [ -z "$PREV_PORT" ] && [ -f /etc/systemd/system/novaos.service ]; then  # installed under the former name
  PREV_PORT="$(sed -n 's/^Environment=\(LAPIOS\|NOVAOS\)_PORT=\([0-9]*\)$/\2/p' /etc/systemd/system/novaos.service | head -n1)"
fi
if [ -f /etc/systemd/system/homepanel.service ]; then
  OLD="$(sed -n 's/^Environment=HOMEPANEL_PORT=\([0-9]*\)$/\1/p' /etc/systemd/system/homepanel.service | head -n1)"
  PREV_PORT="${PREV_PORT:-$OLD}"
fi
PORT="${LAPIOS_PORT:-${PREV_PORT:-80}}"
[[ "$PORT" =~ ^[0-9]+$ ]] && [ "$PORT" -ge 1 ] && [ "$PORT" -le 65535 ] || die "Invalid port: $PORT"
MODE="Install"; [ -d "$APP_DIR" ] && MODE="Update"
# Quick update: LapiOS is installed and working - only the program files are replaced, the system packages, the
# Python environment (unless its requirements changed), the firewall rules and the self-test are left alone.
# FULL=1 forces the complete installation.
QUICK=0
if [ "$MODE" = "Update" ] && [ "${FULL:-0}" != "1" ] && [ -f "$UNIT" ] && [ -x "$APP_DIR/venv/bin/python" ] \
    && "$APP_DIR/venv/bin/python" -c "import fastapi, uvicorn, psutil" >/dev/null 2>&1; then
  QUICK=1
  MODE="Quick update"
fi

echo
echo "${c_b}  ✦ LapiOS $(sed -n 's/^VERSION = "\(.*\)"/\1/p' "$SRC_DIR/app/core.py") – $MODE${c_0}  (port: $PORT)"

# ------------------------------------------------------------------ csomagok
PKG=none
if [ "$QUICK" = "1" ]; then
  step "LapiOS is already installed – only the program files are replaced (full reinstall: FULL=1)"
elif command -v apt-get >/dev/null; then
  step "Package installation"
  export DEBIAN_FRONTEND=noninteractive
  APT_WAIT=(-o DPkg::Lock::Timeout=300)  # wait if something else (e.g. automatic updates) holds the apt lock
  apt-get "${APT_WAIT[@]}" update -qq || warn "The apt-get update command reported an error – continuing."
  apt-get "${APT_WAIT[@]}" install -y -qq python3 python3-venv python3-pip curl ca-certificates util-linux iproute2 \
    iputils-ping smartmontools e2fsprogs openssh-client >/dev/null || die "The apt-get install failed."
  if ! python3 -c "import ensurepip" >/dev/null 2>&1; then
    PYV="$(python3 -c 'import sys; print("%d.%d" % sys.version_info[:2])')"
    apt-get "${APT_WAIT[@]}" install -y -qq "python${PYV}-venv" >/dev/null || true
  fi
  PKG=apt
elif command -v dnf >/dev/null; then
  step "Package installation"
  dnf install -y -q python3 python3-pip curl util-linux iproute iputils smartmontools e2fsprogs openssh-clients >/dev/null || die "A dnf install sikertelen."
  PKG=dnf
elif command -v pacman >/dev/null; then
  step "Package installation"
  pacman -Sy --noconfirm --needed python python-pip curl util-linux iproute2 iputils smartmontools e2fsprogs openssh >/dev/null || die "Pacman installation failed."
  PKG=pacman
elif command -v zypper >/dev/null; then
  step "Package installation"
  zypper --non-interactive install python3 python3-pip curl util-linux iproute2 iputils smartmontools e2fsprogs openssh-clients >/dev/null || die "Zypper installation failed."
  PKG=zypper
else
  warn "Unknown package manager – assuming python3 (with venv) and curl are installed."
fi
if [ "$QUICK" != "1" ]; then
  command -v python3 >/dev/null || die "Python3 not found."
  python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' || die "Python 3.8 or newer is required."
  ok "Python $(python3 -c 'import platform; print(platform.python_version())')"
fi

# The new Python packages come first, while the installed version is still untouched and running: without internet (or
# with a full disk) the update stops here and nothing has changed. Works from any earlier version, also under its old name.
install_deps() {  # $1: python of the virtual environment
  "$1" -m pip install -q --upgrade pip >/dev/null 2>&1 || true
  "$1" -m pip install -q --upgrade -r "$SRC_DIR/requirements.txt" && return 0
  warn "Some packages need to be built – installing the build tools…"
  case "$PKG" in
    apt) apt-get -o DPkg::Lock::Timeout=300 install -y -qq build-essential python3-dev >/dev/null ;;
    dnf) dnf install -y -q gcc python3-devel >/dev/null ;;
    pacman) pacman -S --noconfirm --needed base-devel >/dev/null ;;
    zypper) zypper --non-interactive install gcc python3-devel >/dev/null ;;
    *) return 1 ;;
  esac
  "$1" -m pip install -q --upgrade -r "$SRC_DIR/requirements.txt"
}
DEPS_READY=0
for d in "$APP_DIR" /opt/novaos; do
  if [ -x "$d/venv/bin/python" ] && [ ! -L "$d" ] && "$d/venv/bin/python" -c "import sys" >/dev/null 2>&1; then
    if ! { [ "$QUICK" = "1" ] && cmp -s "$SRC_DIR/requirements.txt" "$d/requirements.txt"; }; then
      step "Preparing the Python packages of the new version"
      install_deps "$d/venv/bin/python" || die "The Python packages could not be downloaded (internet connection?). Nothing was changed, the installed version keeps running."
      ok "Ready"
    fi
    DEPS_READY=1
    break
  fi
done

# If the new version cannot be installed completely or does not start, the previous one is put back
PREV_DIR="$APP_DIR/previous"
ROLLBACK=0
finish() {
  local rc=$?
  [ "$ROLLBACK" = "1" ] || return 0
  ROLLBACK=0
  warn "The update failed – restoring the previous version…"
  systemctl stop $SERVICE >/dev/null 2>&1 || true
  for d in app web tests; do
    if [ -d "$PREV_DIR/$d" ]; then rm -rf "${APP_DIR:?}/$d" && mv "$PREV_DIR/$d" "$APP_DIR/$d"; fi
  done
  for f in requirements.txt uninstall.sh; do if [ -f "$PREV_DIR/$f" ]; then mv -f "$PREV_DIR/$f" "$APP_DIR/$f"; fi; done
  if [ -f "$PREV_DIR/service" ]; then mv -f "$PREV_DIR/service" "$UNIT"; fi
  rm -rf "$PREV_DIR"
  systemctl daemon-reload || true
  systemctl restart $SERVICE && warn "The previous version is running again. Your settings and applications are unchanged." || true
  exit "$rc"
}
trap finish EXIT

# Switching from HomePanel 1.x
if [ -f /etc/systemd/system/homepanel.service ] || [ -d /opt/homepanel ] || [ -d /var/lib/homepanel ]; then
  step "Previous HomePanel installation takeover"
  systemctl disable --now homepanel >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/homepanel.service
  systemctl daemon-reload
  if [ -d /var/lib/homepanel ] && [ ! -L /var/lib/homepanel ] && [ ! -e "$DATA_DIR" ]; then
    mv /var/lib/homepanel "$DATA_DIR"
    ln -s "$DATA_DIR" /var/lib/homepanel
    ok "Settings, Account & Installed Applications"
  fi
  if [ -f /etc/samba/homepanel.conf ]; then
    mv /etc/samba/homepanel.conf /etc/samba/lapios.conf
    sed -i 's#/etc/samba/homepanel.conf#/etc/samba/lapios.conf#' /etc/samba/smb.conf 2>/dev/null || true
    ok "Samba shares mounted"
  fi
  if grep -q '# homepanel$' /etc/fstab 2>/dev/null; then
    cp /etc/fstab /etc/fstab.pre-lapios.bak
    sed -i 's/# homepanel$/# lapios/' /etc/fstab
    ok "Automatic mounts imported"
  fi
  rm -rf /opt/homepanel
fi

# Switching from the former name (NovaOS): service, folders, units, shares, trash, images, backups
if [ -f /etc/systemd/system/novaos.service ] || { [ -d /opt/novaos ] && [ ! -L /opt/novaos ]; } || { [ -d /var/lib/novaos ] && [ ! -L /var/lib/novaos ]; }; then
  step "Renaming NovaOS to LapiOS"
  systemctl disable --now novaos >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/novaos.service /usr/local/bin/novaos
  if [ -d /opt/novaos ] && [ ! -L /opt/novaos ] && [ ! -e "$APP_DIR" ]; then mv /opt/novaos "$APP_DIR"; fi
  if [ -d /var/lib/novaos ] && [ ! -L /var/lib/novaos ] && [ ! -e "$DATA_DIR" ]; then
    mv /var/lib/novaos "$DATA_DIR"
    ln -s "$DATA_DIR" /var/lib/novaos  # existing containers may refer to the old path
  fi
  if [ -L /var/lib/homepanel ]; then ln -sfn "$DATA_DIR" /var/lib/homepanel; fi
  ok "Program, settings and installed applications: $APP_DIR, $DATA_DIR"
  # Drive pools and cloud storage units (the running mounts stay; the new names take effect at the next start)
  for u in /etc/systemd/system/novaos-pool-*.service /etc/systemd/system/novaos-cloud-*.service; do
    [ -e "$u" ] || continue
    n="$(basename "$u")"; new="/etc/systemd/system/lapios-${n#novaos-}"
    was=0; systemctl is-enabled --quiet "$n" 2>/dev/null && was=1
    systemctl disable "$n" >/dev/null 2>&1 || true
    sed -e 's#/var/lib/novaos#/var/lib/lapios#g; s#novaos-#lapios-#g; s#NovaOS#LapiOS#g' "$u" > "$new"
    rm -f "$u"
    if [ "$was" = "1" ]; then systemctl daemon-reload; systemctl enable "$(basename "$new")" >/dev/null 2>&1 || true; fi
    ok "$n -> $(basename "$new")"
  done
  systemctl daemon-reload
  rm -rf /var/cache/novaos-rclone
  if [ -f "$DATA_DIR/rclone.conf" ]; then sed -i 's/^novaos_path = /lapios_path = /' "$DATA_DIR/rclone.conf"; fi
  if [ -f /etc/samba/novaos.conf ]; then
    mv /etc/samba/novaos.conf /etc/samba/lapios.conf
    sed -i 's#/etc/samba/novaos.conf#/etc/samba/lapios.conf#' /etc/samba/smb.conf 2>/dev/null || true
    systemctl reload smbd >/dev/null 2>&1 || systemctl reload smb >/dev/null 2>&1 || true
    ok "Samba shares: /etc/samba/lapios.conf"
  fi
  if grep -q '# novaos$' /etc/fstab 2>/dev/null; then
    cp /etc/fstab /etc/fstab.pre-lapios.bak
    sed -i 's/# novaos$/# lapios/' /etc/fstab
    ok "Automatic mounts (/etc/fstab)"
  fi
  # Trash folders on every mounted file system
  for mp in $(findmnt -rn -o TARGET 2>/dev/null) "$DATA_DIR"; do
    if [ -d "$mp/.novaos-trash" ] && [ ! -e "$mp/.lapios-trash" ]; then mv "$mp/.novaos-trash" "$mp/.lapios-trash" && ok "Trash: $mp" || true; fi
  done
  # Locally built images, app metadata, per-app VPN settings in compose folders
  if command -v docker >/dev/null && docker info >/dev/null 2>&1; then
    for img in $(docker images --format '{{.Repository}}:{{.Tag}}' | grep '^novaos-local/' || true); do
      docker tag "$img" "lapios-local/${img#novaos-local/}" && docker rmi "$img" >/dev/null && ok "Image: lapios-local/${img#novaos-local/}" || warn "Image could not be renamed: $img"
    done
    DIRS="$(docker ps -a --format '{{.Label "com.docker.compose.project.working_dir"}}' 2>/dev/null | sort -u || true)"
  else
    DIRS=""
  fi
  for d in "$DATA_DIR"/apps/* $DIRS; do
    [ -d "$d" ] || continue
    if [ -f "$d/novaos.json" ] && [ ! -e "$d/lapios.json" ]; then mv "$d/novaos.json" "$d/lapios.json"; fi
    if [ -d "$d/.novaos-vpn" ] && [ ! -e "$d/.lapios-vpn" ]; then mv "$d/.novaos-vpn" "$d/.lapios-vpn"; fi
    for f in "$d"/docker-compose.yml "$d"/docker-compose.yaml "$d"/compose.yml "$d"/compose.yaml; do
      if [ -f "$f" ] && grep -q 'novaos' "$f"; then
        sed -i 's#novaos-local/#lapios-local/#g; s#\.novaos-vpn/#.lapios-vpn/#g; s#x-novaos-vpn#x-lapios-vpn#g' "$f" && ok "Compose: $f"
      fi
    done
  done
  # Backups: setting name and the archive names (so they are listed and rotated)
  if [ -f "$DATA_DIR/config.json" ]; then
    python3 - "$DATA_DIR/config.json" <<'PYEOF' || warn "Backup settings could not be converted."
import json, os, re, sys
p = sys.argv[1]
with open(p, encoding="utf-8") as f:
    cfg = json.load(f)
changed = False
for b in cfg.get("backups") or []:
    if "include_novaos" in b:
        b["include_lapios"] = b.pop("include_novaos", True)
        changed = True
    dest = b.get("dest")
    if dest and os.path.isdir(dest):
        for n in os.listdir(dest):
            if re.match(r"^novaos-.*\.tar\.gz(\.part)?$", n) and not os.path.exists(os.path.join(dest, "lapios-" + n[7:])):
                os.rename(os.path.join(dest, n), os.path.join(dest, "lapios-" + n[7:]))
if changed:
    with open(p + ".tmp", "w", encoding="utf-8") as f:
        json.dump(cfg, f, indent=2, ensure_ascii=False)
    os.chmod(p + ".tmp", 0o600)
    os.replace(p + ".tmp", p)
PYEOF
    ok "Backups"
  fi
fi

# port check
if systemctl is-active --quiet $SERVICE 2>/dev/null; then
  step "Stopping running LapiOS for the update"
  systemctl stop $SERVICE
fi
if command -v ss >/dev/null && ss -ltnH "sport = :$PORT" 2>/dev/null | grep . >/dev/null; then
  USER_PROC="$(ss -ltnpH "sport = :$PORT" 2>/dev/null | grep -o 'users:(("[^"]*"' | head -n1 | cut -d'"' -f2 || true)"
  echo
  warn "Port $PORT is already in use${USER_PROC:+ (folyamat: $USER_PROC)}."
  case "$USER_PROC" in
    casaos*) warn "The CasaOS uses it. Shutdown: sudo systemctl disable --now casaos-gateway casaos" ;;
    nginx)   warn "The nginx is in use. Stop: sudo systemctl disable --now nginx" ;;
    apache2|httpd) warn "Apache is using it. Stop: sudo systemctl disable --now $USER_PROC" ;;
    lighttpd) warn "lighttpd uses (e.g., Pi-hole). Stop: sudo systemctl disable --now lighttpd" ;;
    docker-proxy) warn "A Docker container is using – adjust its port." ;;
  esac
  warn "Or install on another port: sudo LAPIOS_PORT=8080 bash install.sh"
  [ "${FORCE:-0}" = "1" ] || die "The port is in use. (You can continue with the FORCE=1 variable.)"
fi

# files
step "Files copied: $APP_DIR"
mkdir -p "$APP_DIR" "$DATA_DIR/apps"
chmod 700 "$DATA_DIR"
rm -rf "$PREV_DIR"
if [ -f "$UNIT" ] && [ -f "$APP_DIR/app/main.py" ]; then  # (after a rename from NovaOS there is no way back)
  mkdir -m 700 "$PREV_DIR"
  for d in app web tests requirements.txt uninstall.sh; do if [ -e "$APP_DIR/$d" ]; then cp -a "$APP_DIR/$d" "$PREV_DIR/"; fi; done
  cp "$UNIT" "$PREV_DIR/service"
  ROLLBACK=1
fi
rm -rf "$APP_DIR/app" "$APP_DIR/tests" "$APP_DIR/web.new"
cp -r "$SRC_DIR/app" "$APP_DIR/app"
cp -r "$SRC_DIR/tests" "$APP_DIR/tests"
cp -r "$SRC_DIR/web" "$APP_DIR/web.new"
if [ -d "$APP_DIR/web/vendor" ]; then cp -r "$APP_DIR/web/vendor" "$APP_DIR/web.new/vendor"; fi
rm -rf "$APP_DIR/web"
mv "$APP_DIR/web.new" "$APP_DIR/web"
cp "$SRC_DIR/requirements.txt" "$SRC_DIR/uninstall.sh" "$APP_DIR/"
find "$APP_DIR/app" "$APP_DIR/web" "$APP_DIR/tests" "$APP_DIR/uninstall.sh" -type f -exec sed -i 's/\r$//' {} +
ok "Done"

# ------------------------------------------------------------------ Python environment
step "Python environment and dependencies"
if [ ! -x "$APP_DIR/venv/bin/python" ] || ! "$APP_DIR/venv/bin/python" -c "import sys" >/dev/null 2>&1; then
  rm -rf "$APP_DIR/venv"
  python3 -m venv "$APP_DIR/venv" || die "venv creation failed (Debian/Ubuntu: apt install python3-venv)."
fi
if [ "$DEPS_READY" = "1" ]; then
  ok "Dependencies are up to date"
else
install_deps "$APP_DIR/venv/bin/python" || die "Python dependencies installation failed."
ok "Dependencies installed"
fi

# ------------------------------------------------------------------ browser components local copy (offline mode)
step "Download web components (terminal, QR code)"
mkdir -p "$APP_DIR/web/vendor"
CDN=https://cdn.jsdelivr.net/npm
# Fixed versions with fixed content: if the CDN provides something else, it will not appear on the interface
fetch() {
  local f="$APP_DIR/web/vendor/$1"
  if [ -f "$f" ] && echo "$3  $f" | sha256sum -c --status 2>/dev/null; then return 0; fi
  curl -fsSL --max-time 30 -o "$f.tmp" "$2" || return 1
  if ! echo "$3  $f.tmp" | sha256sum -c --status; then rm -f "$f.tmp"; warn "Checksum mismatch: $1 – skipped"; return 1; fi
  mv "$f.tmp" "$f"
}
for f in xterm.js xterm.css xterm-addon-fit.js qrcode.js; do  # no old, unverified copy may remain
  case "$f" in
    xterm.js) h=f0aea0f75f48559013ae6643c2479dd737d26da42d5524e6d2b70915ae6523c7 ;;
    xterm.css) h=832f3f2c603b43ad4351ff04970150cc7a873014276db126a6065c6dd81e4872 ;;
    xterm-addon-fit.js) h=10f3194c5f17c1786fb7d5db865c1ec8539b6736a318063fd38bdaaf7c46848f ;;
    qrcode.js) h=18ae399f81182bc9de916e9c77b195df20cc58d6f2d55a62b085a299f1bf1780 ;;
  esac
  if [ -f "$APP_DIR/web/vendor/$f" ] && ! echo "$h  $APP_DIR/web/vendor/$f" | sha256sum -c --status 2>/dev/null; then
    rm -f "$APP_DIR/web/vendor/$f"
  fi
done
if fetch xterm.js "$CDN/xterm@5.3.0/lib/xterm.js" f0aea0f75f48559013ae6643c2479dd737d26da42d5524e6d2b70915ae6523c7 \
  && fetch xterm.css "$CDN/xterm@5.3.0/css/xterm.css" 832f3f2c603b43ad4351ff04970150cc7a873014276db126a6065c6dd81e4872 \
  && fetch xterm-addon-fit.js "$CDN/xterm-addon-fit@0.8.0/lib/xterm-addon-fit.js" 10f3194c5f17c1786fb7d5db865c1ec8539b6736a318063fd38bdaaf7c46848f \
  && fetch qrcode.js "$CDN/qrcode-generator@1.4.4/qrcode.js" 18ae399f81182bc9de916e9c77b195df20cc58d6f2d55a62b085a299f1bf1780; then
  ok "Downloaded – the interface works fully offline without internet"
else
  rm -f "$APP_DIR/web/vendor/"*.tmp
  warn "Could not download everything – the missing parts will be fetched from the CDN by the browser."
fi

# command-line tool
cat > /usr/local/bin/lapios <<EOF
#!/bin/sh
exec $APP_DIR/venv/bin/python $APP_DIR/app/cli.py "\$@"
EOF
chmod 755 /usr/local/bin/lapios
ok "Command-line tool: lapios (help: sudo lapios help)"

# ------------------------------------------------------------------ systemd service
step "System service setup"
cat > "$UNIT" <<EOF
[Unit]
Description=LapiOS - home server dashboard
After=network-online.target docker.service
Wants=network-online.target

[Service]
Type=simple
User=root
WorkingDirectory=$APP_DIR
Environment=LAPIOS_PORT=$PORT
Environment=LAPIOS_DATA=$DATA_DIR
Environment=LAPIOS_UNIT=$SERVICE.service
Environment=PYTHONUNBUFFERED=1
ExecStart=$APP_DIR/venv/bin/python $APP_DIR/app/main.py
Restart=always
RestartSec=3
KillMode=process
TimeoutStopSec=20

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable $SERVICE >/dev/null 2>&1
systemctl restart $SERVICE
ok "$SERVICE.service enabled and started"

if [ "$QUICK" != "1" ] || [ "$PORT" != "${PREV_PORT:-}" ]; then  # quick update: the rule exists unless the port changed
if command -v ufw >/dev/null && ufw status 2>/dev/null | grep "Status: active" >/dev/null; then
  ufw allow "$PORT/tcp" comment LapiOS >/dev/null && ok "UFW: $PORT/tcp is enabled"
fi
if command -v firewall-cmd >/dev/null && firewall-cmd --state >/dev/null 2>&1; then
  firewall-cmd --permanent --add-port="$PORT/tcp" >/dev/null && firewall-cmd --reload >/dev/null && ok "firewalld: $PORT/tcp enabled"
fi

fi

# ------------------------------------------------------------------ Docker (optional)
if [ "$QUICK" != "1" ] && ! command -v docker >/dev/null; then
  WANT="${INSTALL_DOCKER:-}"
  if [ -z "$WANT" ] && [ -t 0 ]; then
    echo
    read -r -p "  The Docker is not installed (required for the app store). Install now? [I/n] " ans || ans=""
    case "${ans,,}" in n|nem|no) WANT=0 ;; *) WANT=1 ;; esac
  fi
  if [ "$WANT" = "1" ]; then
    step "Docker installation (get.docker.com – may take a few minutes)"
    if curl -fsSL https://get.docker.com -o /tmp/get-docker.sh && sh /tmp/get-docker.sh >/tmp/lapios-docker-install.log 2>&1; then
      systemctl enable --now docker >/dev/null 2>&1 || true
      ok "Docker installed ($(docker --version 2>/dev/null))"
    else
      warn "Docker installation failed (log: /tmp/lapios-docker-install.log) – can be installed from the UI and the Docker side later."
    fi
    rm -f /tmp/get-docker.sh
    systemctl restart $SERVICE
  else
    warn "The Docker can be installed later from the Docker interface as well."
  fi
fi

# ------------------------------------------------------------------ startup check
step "Checking startup"
UP=0
for _ in $(seq 1 40); do
  if curl -fs -o /dev/null "http://127.0.0.1:$PORT/api/auth/status"; then UP=1; break; fi
  sleep 1
done
if [ "$UP" != "1" ]; then
  journalctl -u $SERVICE -n 40 --no-pager || true
  die "LapiOS failed to start. Details: sudo lapios logs"
fi
ROLLBACK=0
rm -rf "$PREV_DIR"
ok "The web interface is responding"

if [ "${SKIP_SELFTEST:-0}" != "1" ] && { [ "$QUICK" != "1" ] || [ "${SELFTEST:-0}" = "1" ]; }; then
  step "Self-test (on an isolated test instance, not accessible to your settings)"
  if "$APP_DIR/venv/bin/python" "$APP_DIR/tests/selftest.py"; then
    ok "All tests successful"
  else
    warn "Some tests failed – LapiOS still runs. Details above; can be rerun later: sudo lapios selftest"
  fi
fi

IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
[ -n "$IP" ] || IP="$(hostname)"
URL="http://$IP"; [ "$PORT" = "80" ] || URL="$URL:$PORT"
echo
echo "${c_ok}${c_b} ✦ LapiOS is running!${c_0}"
echo
echo "    Open in browser: ${c_b}$URL${c_0}"
if ! "$APP_DIR/venv/bin/python" -c "import json,sys; sys.exit(0 if json.load(open('$DATA_DIR/config.json')).get('users') else 1)" 2>/dev/null; then
  echo "    Create administrator account on first launch."
fi
echo
echo "    sudo lapios status status"
echo "    sudo lapios logs -f log"
echo "    sudo lapios reset-password forgotten password"
echo "    sudo lapios help for additional commands"
echo
