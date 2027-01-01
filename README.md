<p align="center"><img src="kanos/web/icon.svg" width="120" alt="KanOS logo"></p>
<h1 align="center">KanOS for Linux</h1>
<p align="center">A lightweight, self-hosted home server dashboard for Linux, with a glass dark interface.</p>

> Looking for Windows? See **[KanOS for Windows](https://github.com/Lapi17/KanOS-Windows)**.

## Features

- **Dashboard** - live CPU, memory, GPU, network and disk status, top apps by network use, drag-and-drop app tiles
- **App store** - about 100 ready-made Docker apps from trusted publishers, or your own compose file / `docker run` import
- **Per-app VPN** - route one app through WireGuard with a kill switch; ProtonVPN port forwarding is set up automatically for Transmission
- **File manager** - uploads, trash, share links with expiry and QR code, archives, previews, cloud drives through rclone
- **Storage** - SMART status, mounting, formatting, drive pooling with mergerfs (no reformatting), NAS mounts, Samba shares
- **NVIDIA GPU** - one switch to pass the GPU to a container, for example for Jellyfin transcoding
- **System** - firewall (UFW), scheduled backups, automatic updates, cron, services, logs, web terminal
- **Your own name and logo** - shown in the top left corner, on the login page and on the browser tab (Settings > Appearance)
- **Accounts** - administrators and restricted users, two-factor authentication, password confirmation for critical actions
- **Languages** - English (default) and Hungarian

## Requirements

Linux with systemd and Python 3 (developed on Ubuntu 24.04). Docker can be installed from the interface.

## Install

```sh
git clone <repository-url> kanos-src
cd kanos-src
python3 build_installer.py
sudo bash dist/linux/kanos-installer.sh
```

The interface listens on port 80. To use another port: `sudo KANOS_PORT=8080 bash dist/linux/kanos-installer.sh`

Updates can be installed with one click from **System > Updates from GitHub** (only packages signed with the KanOS release key are accepted), from **System > Update KanOS**, or by running the installer again. If KanOS is already installed, the installer only replaces the program files (quick update); `FULL=1` forces a complete reinstallation. Your accounts, settings and apps are kept. You can update from any earlier version directly to the latest one. Without internet the update stops before changing anything, and if the new version does not start, the previous one is put back.

## Command line

```sh
sudo kanos help
```

Commands include `status`, `logs`, `restart`, `reset-password`, `disable-2fa`, `port`, `selftest` and `uninstall`.

## Development

| Path | Content |
| --- | --- |
| `linux/` | Installer of the Linux edition |
| `windows/` | Installer and [description](windows/README.md) of the Windows edition |
| `kanos/` | The program itself, shared by both editions: |
| `kanos/app/` | Python backend (FastAPI) |
| `kanos/web/` | Vanilla JavaScript interface, no build step |
| `kanos/web/i18n/` | Translations. Keys are the English strings, `{}` is a dynamic value |
| `kanos/tests/selftest.py` | Self-test on an isolated instance |

```sh
python3 kanos/tests/selftest.py
```

KanOS was called LapiOS before version 1.6.0 (and NovaOS before that). An installation under a former name is taken over automatically by the update: service, folders, shares, mounts and apps; accounts and settings are kept. If the new version does not start, the previous one is put back.

## Security

KanOS runs as root, like other server panels. **Do not expose it directly to the internet.** For remote access use a VPN such as Tailscale or WireGuard. This is a hobby project, provided without warranty.

## Support

If you find KanOS useful, you can support it on Solana:

`Dxr2h83Er21BEvMjNChsogznA6NSwX7EsD5kdggLNYJe`

## License

[MIT](LICENSE)
