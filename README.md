<p align="center"><img src="lapios/web/icon.svg" width="120" alt="LapiOS logo"></p>
<h1 align="center">LapiOS for Linux</h1>
<p align="center">A lightweight, self-hosted home server dashboard for Linux, with a glass dark interface.</p>

> Looking for Windows? See **[LapiOS for Windows](https://github.com/Lapi17/LapiOS-Windows)**.

## Features

- **Dashboard** - live CPU, memory, GPU, network and disk status, top apps by network use, drag-and-drop app tiles
- **App store** - about 100 ready-made Docker apps from trusted publishers, or your own compose file / `docker run` import
- **Per-app VPN** - route one app through WireGuard with a kill switch; ProtonVPN port forwarding is set up automatically for Transmission
- **File manager** - uploads, trash, share links with expiry and QR code, archives, previews, cloud drives through rclone
- **Storage** - SMART status, mounting, formatting, drive pooling with mergerfs (no reformatting), NAS mounts, Samba shares
- **NVIDIA GPU** - one switch to pass the GPU to a container, for example for Jellyfin transcoding
- **System** - firewall (UFW), scheduled backups, automatic updates, cron, services, logs, web terminal
- **Your own name and logo** - shown in the top left corner and on the login page (Settings > Appearance)
- **Accounts** - administrators and restricted users, two-factor authentication, password confirmation for critical actions
- **Languages** - English (default) and Hungarian

## Requirements

Linux with systemd and Python 3 (developed on Ubuntu 24.04). Docker can be installed from the interface.

## Install

```sh
git clone <repository-url> lapios-src
cd lapios-src
python3 build_installer.py
sudo bash dist/linux/lapios-installer.sh
```

The interface listens on port 80. To use another port: `sudo LAPIOS_PORT=8080 bash dist/linux/lapios-installer.sh`

Updates can be installed with one click from **System > Updates from GitHub** (only packages signed with the LapiOS release key are accepted), from **System > Update LapiOS**, or by running the installer again. If LapiOS is already installed, the installer only replaces the program files (quick update); `FULL=1` forces a complete reinstallation. Your accounts, settings and apps are kept. You can update from any earlier version directly to the latest one. Without internet the update stops before changing anything, and if the new version does not start, the previous one is put back.

## Command line

```sh
sudo lapios help
```

Commands include `status`, `logs`, `restart`, `reset-password`, `disable-2fa`, `port`, `selftest` and `uninstall`.

## Development

| Path | Content |
| --- | --- |
| `linux/` | Installer of the Linux edition |
| `windows/` | Installer and [description](windows/README.md) of the Windows edition |
| `lapios/` | The program itself, shared by both editions: |
| `lapios/app/` | Python backend (FastAPI) |
| `lapios/web/` | Vanilla JavaScript interface, no build step |
| `lapios/web/i18n/` | Translations. Keys are the English strings, `{}` is a dynamic value |
| `lapios/tests/selftest.py` | Self-test on an isolated instance |

```sh
python3 lapios/tests/selftest.py
```

Installations made under the project's former name (NovaOS) are renamed automatically by the installer (service, folders, images, shares, backups).

## Security

LapiOS runs as root, like other server panels. **Do not expose it directly to the internet.** For remote access use a VPN such as Tailscale or WireGuard. This is a hobby project, provided without warranty.

## Support

If you find LapiOS useful, you can support it on Solana:

`Dxr2h83Er21BEvMjNChsogznA6NSwX7EsD5kdggLNYJe`

## License

[MIT](LICENSE)
