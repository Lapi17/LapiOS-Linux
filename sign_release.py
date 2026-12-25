"""Signs the release packages for the one-click update (System > Updates from GitHub).

    python3 sign_release.py            (after build_installer.py)

Creates dist/linux/lapios-installer-<version>.sh (+ .sig) and dist/windows/LapiOS-Windows-<version>.zip.sig. The private Ed25519
key is read from ~/.config/lapios-release/ed25519.key - it must never be committed or uploaded. Every signature is
checked against the public key built into lapios/app/ghupdate.py before the script finishes.
"""
import os
import re
import shutil
import sys

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey

ROOT = os.path.dirname(os.path.abspath(__file__))
DIST = os.path.join(ROOT, "dist")
KEY = os.path.expanduser("~/.config/lapios-release/ed25519.key")

with open(os.path.join(ROOT, "lapios", "app", "core.py"), encoding="utf-8") as f:
    VERSION = re.search(r'^VERSION = "([^"]+)"', f.read(), re.M).group(1)
with open(os.path.join(ROOT, "lapios", "app", "ghupdate.py"), encoding="utf-8") as f:
    PUBLIC = re.search(r'^RELEASE_PUBLIC_KEY = "([0-9a-f]{64})"', f.read(), re.M).group(1)


def main():
    with open(KEY, "rb") as f:
        key = serialization.load_pem_private_key(f.read(), password=None)
    linux = os.path.join(DIST, "linux", "lapios-installer-%s.sh" % VERSION)
    shutil.copyfile(os.path.join(DIST, "linux", "lapios-installer.sh"), linux)
    pub = Ed25519PublicKey.from_public_bytes(bytes.fromhex(PUBLIC))
    for path in (linux, os.path.join(DIST, "windows", "LapiOS-Windows-%s.zip" % VERSION)):
        with open(path, "rb") as f:
            data = f.read()
        sig = key.sign(data)
        pub.verify(sig, data)  # raises if the key does not match the one built into LapiOS
        with open(path + ".sig", "wb") as f:
            f.write(sig)
        print("signed: %s" % os.path.relpath(path, ROOT))


if __name__ == "__main__":
    sys.exit(main())
