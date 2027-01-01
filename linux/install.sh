#!/usr/bin/env bash
# KanOS installer / updater – run: sudo bash install.sh
# Optional environment variables:
#   KANOS_PORT=80 is the web interface port (default: 80, remains the previous port during updates)
#   INSTALL_DOCKER=1|0 Docker installation without questions (1) or skipping (0)
#   SKIP_SELFTEST=1 skips the end-user self-test (a quick update skips it unless SELFTEST=1)
#   FULL=1 complete reinstallation even if KanOS is already installed (otherwise: quick update of the files)
#   FORCE=1 even if a port is in use
set -euo pipefail

APP_DIR=/opt/kanos
DATA_DIR=/var/lib/kanos
SERVICE=kanos
UNIT=/etc/systemd/system/$SERVICE.service
SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

c_ok=$'\e[32m'; c_err=$'\e[31m'; c_warn=$'\e[33m'; c_info=$'\e[36m'; c_b=$'\e[1m'; c_0=$'\e[0m'
step() { echo; echo "${c_info}==>${c_0} ${c_b}$*${c_0}"; }
ok()   { echo "  ${c_ok}✔${c_0} $*"; }
warn() { echo "  ${c_warn}!${c_0} $*"; }
die()  { echo; echo "${c_err}ERROR:${c_0} $*" >&2; exit 1; }

[ "$(uname -s)" = "Linux" ] || die "KanOS only runs on Linux."
[ "$(id -u)" -eq 0 ] || die "Run as root: sudo bash install.sh"
command -v systemctl >/dev/null || die "The installer requires systemd."
[ -f "$SRC_DIR/app/main.py" ] && [ -d "$SRC_DIR/web" ] || die "Run the installer from the KanOS directory (missing app/ or web/ folder)."

# The project was called NovaOS, then LapiOS: an installation under a former name is taken over (see below)
OLD=""
if [ ! -f "$UNIT" ]; then
  for n in lapios novaos; do
    if [ -f "/etc/systemd/system/$n.service" ]; then OLD="$n"; break; fi
  done
fi

# Update will keep the previous port if no other is specified
PREV_PORT=""
for u in "$UNIT" ${OLD:+"/etc/systemd/system/$OLD.service"}; do
  if [ -z "$PREV_PORT" ] && [ -f "$u" ]; then
    PREV_PORT="$(sed -n 's/^Environment=\(KANOS\|LAPIOS\|NOVAOS\)_PORT=\([0-9]*\)$/\2/p' "$u" | head -n1)"
  fi
done
if [ -f /etc/systemd/system/homepanel.service ]; then
  HP_PORT="$(sed -n 's/^Environment=HOMEPANEL_PORT=\([0-9]*\)$/\1/p' /etc/systemd/system/homepanel.service | head -n1)"
  PREV_PORT="${PREV_PORT:-$HP_PORT}"
fi
# (the web updater of earlier versions passes the port under the former name)
PORT="${KANOS_PORT:-${LAPIOS_PORT:-${NOVAOS_PORT:-${PREV_PORT:-80}}}}"
[[ "$PORT" =~ ^[0-9]+$ ]] && [ "$PORT" -ge 1 ] && [ "$PORT" -le 65535 ] || die "Invalid port: $PORT"
MODE="Install"; if [ -d "$APP_DIR" ] || [ -n "$OLD" ]; then MODE="Update"; fi
# Quick update: KanOS is installed and working - only the program files are replaced, the system packages, the
# Python environment (unless its requirements changed), the firewall rules and the self-test are left alone.
# FULL=1 forces the complete installation.
QUICK=0
CUR_DIR="${OLD:+/opt/$OLD}"; CUR_DIR="${CUR_DIR:-$APP_DIR}"  # where the installed version is now
if [ "$MODE" = "Update" ] && [ "${FULL:-0}" != "1" ] && { [ -f "$UNIT" ] || [ -n "$OLD" ]; } && [ -x "$CUR_DIR/venv/bin/python" ] \
    && "$CUR_DIR/venv/bin/python" -c "import fastapi, uvicorn, psutil" >/dev/null 2>&1; then
  QUICK=1
  MODE="Quick update"
fi

echo
echo "${c_b}  ✦ KanOS $(sed -n 's/^VERSION = "\(.*\)"/\1/p' "$SRC_DIR/app/core.py") – $MODE${c_0}  (port: $PORT)"

# ------------------------------------------------------------------ csomagok
PKG=none
if [ "$QUICK" = "1" ]; then
  step "KanOS is already installed – only the program files are replaced (full reinstall: FULL=1)"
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
if [ -x "$CUR_DIR/venv/bin/python" ] && [ ! -L "$CUR_DIR" ] && "$CUR_DIR/venv/bin/python" -c "import sys" >/dev/null 2>&1; then
  if ! { [ "$QUICK" = "1" ] && cmp -s "$SRC_DIR/requirements.txt" "$CUR_DIR/requirements.txt"; }; then
    step "Preparing the Python packages of the new version"
    install_deps "$CUR_DIR/venv/bin/python" || die "The Python packages could not be downloaded (internet connection?). Nothing was changed, the installed version keeps running."
    ok "Ready"
  fi
  DEPS_READY=1
fi

# If the new version cannot be installed completely or does not start, the previous one is put back
PREV_DIR="$APP_DIR/previous"
ROLLBACK=0
finish() {
  local rc=$?
  [ "$ROLLBACK" = "1" ] || return 0
  ROLLBACK=0
  warn "The update failed – restoring the previous version…"
  systemctl stop $SERVICE >/dev/null 2>&1 || true
  if [ -n "$OLD" ]; then  # the version under the former name is still complete, only its data folder was renamed
    systemctl disable $SERVICE >/dev/null 2>&1 || true
    rm -f "$UNIT" /usr/local/bin/kanos
    rm -rf "${APP_DIR:?}"
    if [ -L "/var/lib/$OLD" ] && [ -d "$DATA_DIR" ]; then
      rm -f "/var/lib/$OLD"
      mv "$DATA_DIR" "/var/lib/$OLD"
      for l in homepanel novaos lapios; do if [ -L "/var/lib/$l" ]; then ln -sfn "/var/lib/$OLD" "/var/lib/$l"; fi; done
      if [ -f "/var/lib/$OLD/config.json.before-kanos" ]; then mv -f "/var/lib/$OLD/config.json.before-kanos" "/var/lib/$OLD/config.json"; fi
    fi
    systemctl daemon-reload || true
    systemctl enable "$OLD" >/dev/null 2>&1 || true
    systemctl restart "$OLD" && warn "The previous version is running again. Your settings and applications are unchanged." || true
    exit "$rc"
  fi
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
    mv /etc/samba/homepanel.conf /etc/samba/kanos.conf
    sed -i 's#/etc/samba/homepanel.conf#/etc/samba/kanos.conf#' /etc/samba/smb.conf 2>/dev/null || true
    ok "Samba shares mounted"
  fi
  if grep -q '# homepanel$' /etc/fstab 2>/dev/null; then
    cp /etc/fstab /etc/fstab.pre-kanos.bak
    sed -i 's/# homepanel$/# kanos/' /etc/fstab
    ok "Automatic mounts imported"
  fi
  rm -rf /opt/homepanel
fi

# Taking over an installation made under a former name (LapiOS, NovaOS), first half: the data folder gets the new name, the
# program is copied. The old program and its service stay until the new one has started, so there is a way back.
if [ -z "$OLD" ]; then  # without a service only the settings may be there (uninstalled, settings kept)
  for n in lapios novaos; do
    if [ ! -e "$DATA_DIR" ] && [ -d "/var/lib/$n" ] && [ ! -L "/var/lib/$n" ]; then
      mv "/var/lib/$n" "$DATA_DIR"
      ln -s "$DATA_DIR" "/var/lib/$n"
      ok "Settings of the earlier installation: $DATA_DIR"
    fi
  done
fi
if [ -n "$OLD" ]; then
  step "Renaming $(case "$OLD" in lapios) echo LapiOS ;; *) echo NovaOS ;; esac) to KanOS"
  OLD_DATA="/var/lib/$OLD"
  if [ -d "$OLD_DATA" ] && [ ! -L "$OLD_DATA" ] && [ -e "$DATA_DIR" ]; then
    [ ! -f "$DATA_DIR/config.json" ] || die "Settings were found both in $OLD_DATA and $DATA_DIR. Move the one you do not need away, then run the installer again. Nothing was changed."
    mv "$DATA_DIR" "$DATA_DIR.unused-$(date +%Y%m%d-%H%M%S)"  # an empty or foreign folder
  fi
  rm -rf "${APP_DIR:?}"  # no service uses it: left there by an interrupted update
  if [ -d "/opt/$OLD/venv" ]; then
    mkdir -p "$APP_DIR"
    cp -a "/opt/$OLD/venv" "$APP_DIR/venv" || { rm -rf "$APP_DIR"; die "Not enough space in /opt? Nothing was changed."; }
    if [ -d "/opt/$OLD/web/vendor" ]; then mkdir -p "$APP_DIR/web"; cp -a "/opt/$OLD/web/vendor" "$APP_DIR/web/vendor"; fi
  fi
  ROLLBACK=1
  systemctl stop "$OLD" >/dev/null 2>&1 || true
  if [ -d "$OLD_DATA" ] && [ ! -L "$OLD_DATA" ]; then
    if [ -f "$OLD_DATA/config.json" ]; then cp -p "$OLD_DATA/config.json" "$OLD_DATA/config.json.before-kanos"; fi
    mv "$OLD_DATA" "$DATA_DIR"
    ln -s "$DATA_DIR" "$OLD_DATA"  # existing containers may refer to the old path
  fi
  for l in homepanel novaos lapios; do if [ -L "/var/lib/$l" ]; then ln -sfn "$DATA_DIR" "/var/lib/$l"; fi; done
  ok "Settings and installed applications: $DATA_DIR"
fi

# Second half, once the new version is running: units, shares, mounts and images that carry a former name
finish_rename() {
  local n u f new was mp img d DIRS
  for n in lapios novaos; do
    systemctl disable "$n" >/dev/null 2>&1 || true
    rm -f "/etc/systemd/system/$n.service"
    if [ -e "/usr/local/bin/$n" ] || [ "$n" = "$OLD" ]; then ln -sfn /usr/local/bin/kanos "/usr/local/bin/$n"; fi  # the old command keeps working
    if [ -d "/opt/$n" ] && [ ! -L "/opt/$n" ]; then rm -rf "/opt/${n:?}"; fi
    # Drive pools and cloud storage units (the running mounts stay; the new names take effect at the next start)
    for u in /etc/systemd/system/$n-pool-*.service /etc/systemd/system/$n-cloud-*.service; do
      [ -e "$u" ] || continue
      f="$(basename "$u")"; new="/etc/systemd/system/kanos-${f#"$n"-}"
      was=0; systemctl is-enabled --quiet "$f" 2>/dev/null && was=1
      systemctl disable "$f" >/dev/null 2>&1 || true
      # (the cache folder keeps its name: it may hold files that are not uploaded yet)
      sed -e "s#/var/lib/$n/#/var/lib/kanos/#g; s#$n-pool-#kanos-pool-#g; s#$n-cloud-#kanos-cloud-#g; s#fsname=$n-#fsname=kanos-#g; s#LapiOS#KanOS#g; s#NovaOS#KanOS#g" "$u" > "$new"
      rm -f "$u"
      if [ "$was" = "1" ]; then systemctl daemon-reload; systemctl enable "$(basename "$new")" >/dev/null 2>&1 || true; fi
      ok "$f -> $(basename "$new")"
    done
    if [ -f "$DATA_DIR/rclone.conf" ]; then sed -i "s/^${n}_path = /kanos_path = /" "$DATA_DIR/rclone.conf"; fi
    if [ -f "/etc/samba/$n.conf" ] && [ ! -e /etc/samba/kanos.conf ]; then
      mv "/etc/samba/$n.conf" /etc/samba/kanos.conf
      sed -i "s#/etc/samba/$n.conf#/etc/samba/kanos.conf#" /etc/samba/smb.conf 2>/dev/null || true
      systemctl reload smbd >/dev/null 2>&1 || systemctl reload smb >/dev/null 2>&1 || true
      ok "Samba shares: /etc/samba/kanos.conf"
    fi
    if [ -d "/etc/$n" ]; then  # passwords of the network drives
      mkdir -p /etc/kanos
      chmod 700 /etc/kanos
      for f in "/etc/$n"/*; do if [ -f "$f" ] && [ ! -e "/etc/kanos/$(basename "$f")" ]; then cp -p "$f" /etc/kanos/; fi; done
    fi
    if grep -q "# $n\$\|=/etc/$n/" /etc/fstab 2>/dev/null; then
      cp -p /etc/fstab "/etc/fstab.pre-kanos.bak"
      sed -i "s/# $n\$/# kanos/; s#=/etc/$n/#=/etc/kanos/#g" /etc/fstab
      ok "Automatic mounts (/etc/fstab)"
    fi
    if [ -d "/etc/$n" ] && ! grep -q "/etc/$n/" /etc/fstab 2>/dev/null; then rm -rf "/etc/${n:?}"; fi
    # Trash folders on every mounted file system
    findmnt -rn -o TARGET 2>/dev/null | while IFS= read -r mp; do
      mp="$(printf '%b' "$mp")"
      if [ -d "$mp/.$n-trash" ] && [ ! -e "$mp/.kanos-trash" ]; then mv "$mp/.$n-trash" "$mp/.kanos-trash" 2>/dev/null && ok "Trash: $mp" || true; fi
    done
    # Locally built images
    if command -v docker >/dev/null && docker info >/dev/null 2>&1; then
      DIRS="$(docker ps -a --format '{{.Label "com.docker.compose.project.working_dir"}}' 2>/dev/null | sort -u || true)"
      for img in $(docker images --format '{{.Repository}}:{{.Tag}}' | grep "^$n-local/" || true); do
        new="kanos-local/${img#"$n"-local/}"
        docker tag "$img" "$new" || continue
        for f in "$DATA_DIR"/apps/*/*.y*ml $(for d in $DIRS; do echo "$d/docker-compose.yml"; done); do
          if [ -f "$f" ] && grep -q "$img" "$f"; then sed -i "s#$img#$new#g" "$f"; fi
        done
        docker rmi "$img" >/dev/null 2>&1 || true
        ok "Image: $new"
      done
    fi
  done
  systemctl daemon-reload
  rm -f "$DATA_DIR/config.json.before-kanos"
}

# port check
if systemctl is-active --quiet $SERVICE 2>/dev/null; then
  step "Stopping running KanOS for the update"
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
  warn "Or install on another port: sudo KANOS_PORT=8080 bash install.sh"
  [ "${FORCE:-0}" = "1" ] || die "The port is in use. (You can continue with the FORCE=1 variable.)"
fi

# files
step "Files copied: $APP_DIR"
mkdir -p "$APP_DIR" "$DATA_DIR/apps"
chmod 700 "$DATA_DIR"
rm -rf "$PREV_DIR"
if [ -z "$OLD" ] && [ -f "$UNIT" ] && [ -f "$APP_DIR/app/main.py" ]; then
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
cat > /usr/local/bin/kanos <<EOF
#!/bin/sh
exec $APP_DIR/venv/bin/python $APP_DIR/app/cli.py "\$@"
EOF
chmod 755 /usr/local/bin/kanos
ok "Command-line tool: kanos (help: sudo kanos help)"

# ------------------------------------------------------------------ systemd service
step "System service setup"
cat > "$UNIT" <<EOF
[Unit]
Description=KanOS - home server dashboard
After=network-online.target docker.service
Wants=network-online.target

[Service]
Type=simple
User=root
WorkingDirectory=$APP_DIR
Environment=KANOS_PORT=$PORT
Environment=KANOS_DATA=$DATA_DIR
Environment=KANOS_UNIT=$SERVICE.service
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
  ufw allow "$PORT/tcp" comment KanOS >/dev/null && ok "UFW: $PORT/tcp is enabled"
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
    if curl -fsSL https://get.docker.com -o /tmp/get-docker.sh && sh /tmp/get-docker.sh >/tmp/kanos-docker-install.log 2>&1; then
      systemctl enable --now docker >/dev/null 2>&1 || true
      ok "Docker installed ($(docker --version 2>/dev/null))"
    else
      warn "Docker installation failed (log: /tmp/kanos-docker-install.log) – can be installed from the UI and the Docker side later."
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
  die "KanOS failed to start. Details: sudo kanos logs"
fi
ROLLBACK=0
rm -rf "$PREV_DIR"
ok "The web interface is responding"
if [ -n "$OLD" ]; then
  step "Finishing the change of name"
  finish_rename || warn "Something could not be renamed - KanOS runs, see the messages above."
fi

if [ "${SKIP_SELFTEST:-0}" != "1" ] && { [ "$QUICK" != "1" ] || [ "${SELFTEST:-0}" = "1" ]; }; then
  step "Self-test (on an isolated test instance, not accessible to your settings)"
  if "$APP_DIR/venv/bin/python" "$APP_DIR/tests/selftest.py"; then
    ok "All tests successful"
  else
    warn "Some tests failed – KanOS still runs. Details above; can be rerun later: sudo kanos selftest"
  fi
fi

IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
[ -n "$IP" ] || IP="$(hostname)"
URL="http://$IP"; [ "$PORT" = "80" ] || URL="$URL:$PORT"
echo
echo "${c_ok}${c_b} ✦ KanOS is running!${c_0}"
echo
echo "    Open in browser: ${c_b}$URL${c_0}"
if ! "$APP_DIR/venv/bin/python" -c "import json,sys; sys.exit(0 if json.load(open('$DATA_DIR/config.json')).get('users') else 1)" 2>/dev/null; then
  echo "    Create administrator account on first launch."
fi
echo
echo "    sudo kanos status status"
echo "    sudo kanos logs -f log"
echo "    sudo kanos reset-password forgotten password"
echo "    sudo kanos help for additional commands"
echo
