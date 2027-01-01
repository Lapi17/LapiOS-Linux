"""KanOS installer package creation: python build_installer.py

    kanos/   the program itself, shared by both editions
    linux/    installer of the Linux edition    ->  dist/linux/kanos-installer.sh (single file, self-extracting),
                                                    dist/linux/kanos-<version>.zip (sudo bash kanos/install.sh)
    windows/  installer of the Windows edition  ->  dist/windows/KanOS-Windows-<version>.zip
"""
import base64
import io
import os
import re
import tarfile
import zipfile

ROOT = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(ROOT, "kanos")
DIST_LINUX = os.path.join(ROOT, "dist", "linux")
DIST_WINDOWS = os.path.join(ROOT, "dist", "windows")
SKIP_DIRS = {"__pycache__", "vendor"}
EXEC = (".sh",)

with open(os.path.join(SRC, "app", "core.py"), encoding="utf-8") as f:
    VERSION = re.search(r'^VERSION = "([^"]+)"', f.read(), re.M).group(1)


def files(folder=SRC, top="kanos/"):
    """(name in the package, content, mode) of every file of a folder."""
    for root, dirs, names in os.walk(folder):
        dirs[:] = sorted(d for d in dirs if d not in SKIP_DIRS)
        for n in sorted(names):
            if n.endswith((".pyc", ".pyo")):
                continue
            full = os.path.join(root, n)
            arc = top + os.path.relpath(full, folder).replace(os.sep, "/")
            with open(full, "rb") as fh:
                data = fh.read()
            if n == "Dockerfile" or n.endswith((".py", ".sh", ".js", ".css", ".html", ".json", ".md", ".txt", ".svg", ".webmanifest")):
                data = data.replace(b"\r\n", b"\n")  # Linux command-line arguments
            yield arc, data, 0o755 if n.endswith(EXEC) else 0o644


def build_windows(name):
    """<name>-Windows-<version>.zip: install.cmd / install.ps1 at the top, app/, web/, tests/ beside them."""
    top = "%s-Windows-%s/" % (name, VERSION)
    zpath = os.path.join(DIST_WINDOWS, "%s-Windows-%s.zip" % (name, VERSION))
    with zipfile.ZipFile(zpath, "w", zipfile.ZIP_DEFLATED) as zf:
        for path, data, _mode in list(files(os.path.join(ROOT, "windows"), "")) + list(files(SRC, "")):
            if path.endswith((".ps1", ".cmd", ".txt")):
                data = data.replace(b"\r\n", b"\n").replace(b"\n", b"\r\n")  # Windows line endings
            zi = zipfile.ZipInfo(top + path, date_time=(2026, 10, 25, 12, 0, 0))
            zi.compress_type = zipfile.ZIP_DEFLATED
            zf.writestr(zi, data)
        with open(os.path.join(ROOT, "LICENSE"), "rb") as fh:
            zi = zipfile.ZipInfo(top + "LICENSE", date_time=(2026, 10, 25, 12, 0, 0))
            zi.compress_type = zipfile.ZIP_DEFLATED
            zf.writestr(zi, fh.read())
    print("  %s  (%d KB)" % (zpath, os.path.getsize(zpath) // 1024))
    return zpath


def build():
    os.makedirs(DIST_LINUX, exist_ok=True)
    os.makedirs(DIST_WINDOWS, exist_ok=True)
    items = list(files()) + list(files(os.path.join(ROOT, "linux")))

    tbuf = io.BytesIO()
    with tarfile.open(fileobj=tbuf, mode="w:gz", compresslevel=9) as tf:
        dirs = set()
        for arc, data, mode in items:
            parts = arc.split("/")[:-1]
            for i in range(1, len(parts) + 1):
                d = "/".join(parts[:i])
                if d not in dirs:
                    dirs.add(d)
                    ti = tarfile.TarInfo(d)
                    ti.type = tarfile.DIRTYPE
                    ti.mode = 0o755
                    tf.addfile(ti)
            ti = tarfile.TarInfo(arc)
            ti.size = len(data)
            ti.mode = mode
            tf.addfile(ti, io.BytesIO(data))
    payload = base64.encodebytes(tbuf.getvalue()).decode()

    script = """#!/usr/bin/env bash
# KanOS %(v)s - self-extracting installer
# LapiOS %(v)s - the former name, for the web updater of the earlier versions
# Usage:          sudo bash kanos-installer.sh
# Another port:   sudo KANOS_PORT=8080 bash kanos-installer.sh
set -euo pipefail
if [ "$(id -u)" -ne 0 ]; then echo "Run as root:  sudo bash $0"; exit 1; fi
command -v tar >/dev/null && command -v base64 >/dev/null || { echo "The tar and base64 commands are required."; exit 1; }
TMP="$(mktemp -d /tmp/kanos-install.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
# The updaters of earlier versions (NovaOS, LapiOS) recognise the installer by these markers:
: <<'__OLD_MARKER__'
__NOVAOS_PAYLOAD_BELOW__
__LAPIOS_PAYLOAD_BELOW__
__OLD_MARKER__
LINE="$(awk '/^__KANOS_PAYLOAD_BELOW__$/ { print NR + 1; exit 0 }' "$0")"
tail -n +"$LINE" "$0" | base64 -d | tar -xzf - -C "$TMP" || { echo "The installer is corrupted (incomplete download or copy?)."; exit 1; }
bash "$TMP/kanos/install.sh" "$@"
exit $?
__KANOS_PAYLOAD_BELOW__
""" % {"v": VERSION}
    inst = os.path.join(DIST_LINUX, "kanos-installer.sh")
    with open(inst, "w", encoding="utf-8", newline="\n") as f:
        f.write(script + payload)

    zpath = os.path.join(DIST_LINUX, "kanos-%s.zip" % VERSION)
    with zipfile.ZipFile(zpath, "w", zipfile.ZIP_DEFLATED) as zf:
        for arc, data, mode in items:
            zi = zipfile.ZipInfo(arc, date_time=(2026, 10, 25, 12, 0, 0))
            zi.external_attr = (0o100000 | mode) << 16
            zi.compress_type = zipfile.ZIP_DEFLATED
            zf.writestr(zi, data)

    print("KanOS %s" % VERSION)
    print("  %s (%d KB, %d file)" % (inst, os.path.getsize(inst) // 1024, len(items)))
    print("  %s  (%d KB)" % (zpath, os.path.getsize(zpath) // 1024))
    build_windows("KanOS")
    build_windows("LapiOS")  # for the one-click update of the earlier versions: same content, former name
    return inst, zpath


if __name__ == "__main__":
    build()
