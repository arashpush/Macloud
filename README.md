# Macloud

**Macloud** is a lightweight, native macOS SwiftUI app that lets you share any local folder to **Android TV (VLC)** and other devices on your Wi-Fi / LAN with one click — no complex macOS SMB File Sharing setup required.

## Features

- **FTP Server (with Username & Password)**: Works directly with VLC's **Add a server → FTP** (`PASV` / `EPSV`, `UTF8`, `LIST` / `MLSD`, `REST` seeking for smooth 4K/HD playback, and Bonjour `_ftp._tcp` discovery).
- **DLNA / UPnP Auto-Discovery**: Optional SSDP & ContentDirectory support so **VLC → Local Network** on Android TV discovers your Mac folder automatically.
- **HTTP & WebDAV Streaming**: Supports `Range` requests (`206 Partial Content`) and a clean browser directory view, plus a scannable QR Code.
- **Green On Air Mode**: Turns the Dock icon, Menu Bar icon, On Air button, and Liquid Glass backdrop green with a live glow while broadcasting.
- **Keep Mac Awake**: Prevents idle system sleep while On Air.
- **Read-Only by Design**: Devices on your network can browse and stream media without modifying or deleting your files.

## Download

Download the latest `Macloud-1.0.0.zip` from the [Releases](https://github.com/arashpush/Macloud/releases) page, unzip it, and move `Macloud.app` to `/Applications`.

> **Note:** Since the app is ad-hoc signed, on first launch you may need to right-click `Macloud.app` → **Open** (or allow it in **System Settings → Privacy & Security**).

## How to Connect from VLC on Android TV

1. Open **Macloud** on your Mac, choose a folder, and click **Go On Air**.
2. On your **Android TV**, open **VLC**:
   - **Auto-Discover (DLNA):** Go to **Local Network** and select **Macloud Media**.
   - **FTP (with Password):** Go to **Browsing / Local Network → Add a server → FTP**, enter the **Server IP**, **Port (`2121`)**, **Username**, and **Password** shown in Macloud.

## Build from Source

Requires macOS 14+ (Liquid Glass UI on macOS 26+) and Swift / Xcode Command Line Tools:

```bash
./build_app.sh
open build/Macloud.app
```

## Developer

Created by **Arash** ([@arashpush](https://github.com/arashpush)) — MIT License.
