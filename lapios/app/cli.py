"""LapiOS command-line tool: sudo lapios <command>"""
import getpass
import os
import re
import subprocess
import sys

SERVICE = "novaos" if os.path.exists("/etc/systemd/system/novaos.service") else "lapios"  # former project name
UNIT = "/etc/systemd/system/%s.service" % SERVICE
APP = os.path.dirname(os.path.abspath(__file__))
BASE = os.path.dirname(APP)

HELP = """LapiOS command-line tool

Usage:  sudo lapios <command>

  status              status and access URL
  logs [-f]           log (-f follows it live)
  restart|start|stop  control the service
  reset-password      reset a forgotten password
  disable-2fa NAME    turn off two-factor authentication (lost phone)
  create-admin        create a new administrator account
  port NUMBER         change the web interface port
  selftest            run the full self-test (on an isolated instance)
  version             show the version
  uninstall           remove LapiOS
"""


def unit_env(key, default=None):
    try:
        with open(UNIT) as f:
            for line in f:
                m = re.match(r"^Environment=%s=(.*)$" % key, line.strip())
                if m:
                    return m.group(1)
    except OSError:
        pass
    return default


def need_root():
    if os.geteuid() != 0:
        sys.exit("Run as root: sudo lapios " + " ".join(sys.argv[1:]))


def systemctl(*args):
    return subprocess.call(["systemctl"] + list(args))


def load_core():
    os.environ.setdefault("LAPIOS_DATA", unit_env("LAPIOS_DATA", "/var/lib/%s" % SERVICE))
    sys.path.insert(0, APP)
    import core
    return core


def ask_password():
    while True:
        p1 = getpass.getpass("New password (min. 8 characters): ")
        if len(p1) < 8:
            print("Too short.")
            continue
        if getpass.getpass("Repeat password: ") != p1:
            print("The two passwords do not match.")
            continue
        return p1


def with_service_stopped(fn):
    """The configuration can only be modified while the service is stopped (otherwise it will overwrite the
    memory)."""
    was_active = subprocess.call(["systemctl", "is-active", "--quiet", "lapios"]) == 0
    if was_active:
        systemctl("stop", SERVICE)
    try:
        fn()
    finally:
        if was_active:
            systemctl("start", SERVICE)


def cmd_reset_password(args):
    need_root()
    core = load_core()
    users = core.users()
    if not users:
        print("No user exists – open the interface in your browser to create an account.")
        return
    admins = [n for n, u in users.items() if u.get("role") == "admin"]
    print("Users: " + ", ".join("%s%s" % (n, " (admin)" if n in admins else "") for n in sorted(users)))
    name = (args[0] if args else input("Username [%s]: " % (admins[0] if admins else "")).strip()) or admins[0]
    if name not in users:
        sys.exit("User not found: %s" % name)
    pw = ask_password()

    def go():
        c = load_core()
        c.config.load()
        c.set_password(name, pw)
        c.events.add("warn", "Password reset from command line", name, "security")
    with_service_stopped(go)
    print("Ready. Log in with the new password.")


def cmd_disable_2fa(args):
    need_root()
    if not args:
        sys.exit("Use: sudo lapios disable-2fa USERNAME")

    def go():
        c = load_core()
        c.config.load()
        u = c.users().get(args[0])
        if not u:
            sys.exit("User not found.")
        u.pop("totp", None)
        u.pop("totp_last", None)
        c.config.save()
        c.events.add("warn", "2FA disabled from command line", args[0], "security")
    with_service_stopped(go)
    print("Two-factor authentication is disabled.")


def cmd_create_admin(args):
    need_root()
    core = load_core()
    name = input("New administrator user name: ").strip()
    if not core.USER_RE.match(name):
        sys.exit("Invalid username (3-32 characters: letter, number, . _ - @).")
    if name in core.users():
        sys.exit("Such user already exists (use the reset-password command).")
    pw = ask_password()

    def go():
        c = load_core()
        c.config.load()
        c.create_user(name, pw, "admin")
    with_service_stopped(go)
    print("Administrator created: %s" % name)


def cmd_port(args):
    need_root()
    if not args or not args[0].isdigit() or not 1 <= int(args[0]) <= 65535:
        sys.exit("Use: sudo lapios port 8080")
    with open(UNIT) as f:
        text = f.read()
    text = re.sub(r"Environment=LAPIOS_PORT=\d+", "Environment=LAPIOS_PORT=%s" % args[0], text)
    with open(UNIT, "w") as f:
        f.write(text)
    systemctl("daemon-reload")
    systemctl("restart", SERVICE)
    if subprocess.call(["sh", "-c", "command -v ufw >/dev/null && ufw status | grep -q 'Status: active'"]) == 0:
        subprocess.call(["ufw", "allow", "%s/tcp" % args[0]])
    print("The LapiOS is now accessible on port %s." % args[0])


def cmd_status(_args):
    systemctl("--no-pager", "status", SERVICE)
    port = unit_env("LAPIOS_PORT", "80")
    try:
        ip = subprocess.check_output(["hostname", "-I"], text=True).split()[0]
    except Exception:
        ip = "SZERVER_IP"
    print("Web interface: http://%s%s" % (ip, "" if port == "80" else ":" + port))


def main():
    args = sys.argv[1:]
    if not args or args[0] in ("help", "-h", "--help"):
        print(HELP)
        return
    cmd, rest = args[0], args[1:]
    if cmd == "status":
        cmd_status(rest)
    elif cmd == "logs":
        os.execvp("journalctl", ["journalctl", "-u", SERVICE, "--no-pager", "-n", "200"] +
                  (["-f"] if "-f" in rest else []))
    elif cmd in ("restart", "start", "stop"):
        need_root()
        sys.exit(systemctl(cmd, SERVICE))
    elif cmd == "reset-password":
        cmd_reset_password(rest)
    elif cmd == "disable-2fa":
        cmd_disable_2fa(rest)
    elif cmd == "create-admin":
        cmd_create_admin(rest)
    elif cmd == "port":
        cmd_port(rest)
    elif cmd == "selftest":
        need_root()
        sys.exit(subprocess.call([sys.executable, os.path.join(BASE, "tests", "selftest.py")] + rest))
    elif cmd == "version":
        print(load_core().VERSION)
    elif cmd == "uninstall":
        need_root()
        os.execvp("bash", ["bash", os.path.join(BASE, "uninstall.sh")] + rest)
    else:
        print("Unknown command: %s\n" % cmd)
        print(HELP)
        sys.exit(2)


if __name__ == "__main__":
    main()
