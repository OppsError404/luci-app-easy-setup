# LuCI Easy Setup

A single LuCI page for WAN, Wi-Fi and guest-network setup on OpenWrt.

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE) ![OpenWrt](https://img.shields.io/badge/OpenWrt-25.12%20%7C%2024.10-00b5e2) ![Architecture](https://img.shields.io/badge/arch-all-lightgrey)

**Official upstream repository for the `luci-app-easy-setup` package.**

---

## Overview

Easy Setup brings internet, Wi-Fi and guest-network settings together on one page, so common router changes take a few clicks instead of hunting through several menus.

---

## Requirements

| Package | Needed for |
|---|---|
| `luci-base` | LuCI framework; native ucode, UCI/ubus/fs bindings |
| `rpcd-mod-iwinfo` | Hardware channels, modes, TX power, signal, scan |
| `ip-bridge` | VLAN-aware WAN port detection |
| `wpad` (full) | *Optional* — WPA3-SAE, 802.11k/v roaming, WNM sleep mode |

`rpcd-mod-iwinfo` and `ip-bridge` are declared explicitly rather than relying on a transitive install: the generic fallbacks do not provide equivalent hardware or regulatory data.

---

## Install

> **Downloading from GitHub:** GitHub [dropped an older HTTPS security method][1], and OpenWrt's built-in `wget` can time out on release links. The commands below use `curl`.

[1]: https://github.blog/changelog/2026-09-15-sha-1-in-https-on-github-sunset

### OpenWrt 25.12 or newer (`.apk`)

```sh
apk update && \
apk add curl && \
curl -fL -o /tmp/luci-app-easy-setup.apk \
  "https://github.com/OppsError404/luci-app-easy-setup/releases/download/v2.0.1-r3/luci-app-easy-setup-2.0.1-r3.apk" && \
apk add --allow-untrusted /tmp/luci-app-easy-setup.apk && \
rm -f /tmp/luci-app-easy-setup.apk
```

### OpenWrt 24.10.5 or older (`.ipk`)

```sh
opkg update && \
opkg install curl && \
curl -fL -o /tmp/luci-app-easy-setup.ipk \
  "https://github.com/OppsError404/luci-app-easy-setup/releases/download/v2.0.1-r3/luci-app-easy-setup_2.0.1-r3.ipk" && \
opkg install /tmp/luci-app-easy-setup.ipk && \
rm -f /tmp/luci-app-easy-setup.ipk
```

Then open **Network → Easy Setup** in LuCI.

### Uninstall

#### OpenWrt 25.12 or newer (`.apk`)

```sh
apk del luci-app-easy-setup
```

#### OpenWrt 24.10.5 or older (`.ipk`)

```sh
opkg remove luci-app-easy-setup
```

---

## Features

### Internet (WAN)

- **Protocol switching** — DHCP, PPPoE, Static IP or WISP/Wireless without losing the existing interface config
- **PPPoE auth failure diagnosis** — reports authentication errors in plain language
- **IPv6** — WAN IPv6 toggle for SLAAC or DHCPv6 upstream, plus LAN IPv6 with DHCPv6 server and router advertisements
- **DNS** — custom servers with validation, plus **Query All DNS Servers** (ask every resolver, use the first reply)
- **MAC override** — set a custom WAN MAC address
- **MTU** — override the negotiated MTU, or leave it blank to keep the automatic value
- **Flow Offloading** — software and hardware offload, mutually exclusive
- **Packet Steering** — Disabled, Enabled, or Enabled (all CPUs)
- **WAN port detection** — auto-detects the physical WAN port from switch topology
- **Reconnect** — one-click WAN reconnect with status feedback

### WISP / Wireless Uplink

- **Wi-Fi as the internet connection** — join an existing wireless network and use it instead of the Ethernet WAN port
- **Per-radio scan** — lists nearby access points with signal, security, channel and width
- **Hidden networks** — join a non-broadcasting network by typing its name
- **Trial before commit** — the password is proven with a trial association before the cable uplink is switched off, so a wrong password leaves the setup untouched
- **Supported security** — Open, WPA2-PSK, WPA3-SAE, WPA2/WPA3 mixed (enterprise and WPA1-only networks are skipped)
- **Client card per radio** — join state, SSID, channel, address, gateway and signal
- **Change network / Disconnect** — pick another access point, or return to the cable
- **Channel and width locking** — the client radio follows the AP's channel; width options are capped at what the AP can negotiate
- **Radio state restored** — joining re-enables a switched-off radio and removes it again on disconnect

### Radio

- **Per-band panels** — independent configuration for 2.4 GHz, 5 GHz and 6 GHz
- **Channel selection** — populated from hardware capability via iwinfo
- **Channel width** — 20/40/80/160/320 MHz with hardware support detection
- **TX power** — 100%, 75%, 50%, 25% tiers up to hardware maximum (dBm), or Auto
- **Country code** — searchable ISO country list
- **Wi-Fi mode** — 802.11 b/g/n/ac/ax/be with backward compatibility detection

### Access Points

- **Per-band SSID cards** — add, edit and delete SSIDs independently per radio
- **Security modes** — Open, WPA, WPA2, WPA/WPA2 mixed, and WPA3 when the supplicant supports SAE
- **WPA3 detection** — probes the running wpad for SAE support before offering WPA3
- **Password show/hide** — with visual confirmation
- **Roaming Assist** — 802.11k/v neighbour reports and BSS transition per SSID
- **Client Isolation** — block client-to-client traffic per SSID
- **Power Saving** — WNM sleep mode per SSID

### Guest Network

- **Per-band guest SSID** — independent SSID, security and password per radio, each with its own enable toggle
- **Client Isolation** — per-band client isolation, on by default
- **Roaming Assist and Power Saving** — per-band 802.11k/v and WNM sleep mode
- **Auto DHCP pool** — a dedicated guest range is calculated from the gateway IP (150 leases, 1-hour TTL)
- **Gateway IP** — the router address on the guest network, editable, /24 assumed
- **Auto firewall rules** — forwarding to WAN plus an isolation zone that blocks LAN access
- **Subnet conflict detection** — warns when the guest gateway IP collides with an existing subnet
- **Fix Automatically** — one-click repair of missing guest firewall/DHCP/network components
- **Per-SSID removal** — remove one guest SSID without touching the others

### Smart AP

- **Cross-band unified SSID** — one SSID across 2.4/5/6 GHz
- **WPA3 detection with warning** — flags a minimal wpad without SAE support
- **Per-band SSID/key/encryption** — independent settings inside the unified setup
- **Per-band toggles** — Roaming Assist, Client Isolation and Power Saving
- **Candidate detection** — shows only bands that are actually available
- **Config mismatch indicator** — highlights when bands differ from each other and offers Configure & Merge
- **Dirty-tracking** — saves only the bands you changed
- **Per-AP deletion** — remove individual Smart AP entries

---

## Usage

### Web interface

**Network → Easy Setup**, then use the tab bar:

```
Internet │ Wireless ▾ (Radio Settings · Access Points · Smart APs · Guest APs)
```

Each tab is a separate page, so it can be bookmarked or opened directly.

### Service commands

```sh
/etc/init.d/easy_setup start      # unpack gzipped assets to /tmp
/etc/init.d/easy_setup stop       # remove asset symlinks
/etc/init.d/easy_setup restart
/etc/init.d/easy_setup enable     # at boot
/etc/init.d/easy_setup disable
```

### URLs

```
/cgi-bin/luci/admin/network/easy_setup          # Internet
/cgi-bin/luci/admin/network/easy_setup/radio    # Radio
/cgi-bin/luci/admin/network/easy_setup/aps      # Access Points
/cgi-bin/luci/admin/network/easy_setup/guest    # Guest
/cgi-bin/luci/admin/network/easy_setup/smart_ap # Smart AP
```

---

## Configuration

No application config file is needed. Everything is written to standard OpenWrt UCI:

| File | What lives there |
|---|---|
| `/etc/config/network` | WAN interface, IPv6, DNS, MAC, MTU, Wi-Fi uplink interface |
| `/etc/config/wireless` | Radio settings, SSIDs, security, guest, Smart AP, client station |
| `/etc/config/firewall` | Guest forwarding and isolation zones |
| `/etc/config/dhcp` | Guest DHCP pool, DNS query-all-servers switch |

Runtime state (compressed assets, connectivity cache, private operation snapshots) lives under `/tmp` and is reset on reboot:

```
/tmp/luci-static/resources/view/easy_setup/   # unpacked page assets
/tmp/easy_setup/                              # caches, locks, snapshots
```

---

## Screenshots

<p align="center">
  <img src="screenshots/internet-settings.png" alt="Internet (WAN) settings" width="720">
  <br>
  <em>Internet — WAN status, DNS, MTU and offload controls</em>
</p>

<p align="center">
  <img src="screenshots/wireless-options.png" alt="Wireless options" width="720">
  <br>
  <em>Wireless — Radio Settings, Access Points, Smart APs and Guest APs</em>
</p>

---

## Developer guide

Source layout, request path, asset pipeline and editing guide live in [DEVELOPER.md](DEVELOPER.md).

---

## License and support

MIT — see [LICENSE](LICENSE).

When reporting an issue, include the OpenWrt version, the hardware platform and the steps to reproduce.

### See also

- [luci-app-dashboard](https://github.com/OppsError404/luci-app-dashboard) — realtime system monitoring and vnStat backups
- [luci-app-client-monitor](https://github.com/OppsError404/luci-app-client-monitor) — per-client traffic monitoring
