# Developer Guide

Architecture, source layout and contribution notes for `luci-app-easy-setup`.

---

## Interface map

Easy Setup replaces juggling several LuCI pages with one interface, organised into tabs:

| Tab | What it configures |
|---|---|
| **Internet** | WAN protocol (DHCP, Static IP, PPPoE, or WISP/Wireless), IPv6, DNS, MTU, MAC |
| **Radio** | Per-band channel, width, TX power, country, Wi-Fi mode |
| **Access Points** | SSIDs, security, Roaming Assist, Client Isolation, Power Saving |
| **Guest** | Isolated guest network with its own DHCP pool and firewall zone |
| **Smart AP** | One SSID spanning 2.4 GHz, 5 GHz and 6 GHz |

```mermaid
flowchart LR
    UI[LuCI page] -->|ubus /ubus| RPCD[rpcd plugin<br>easy_setup.uc]
    RPCD -->|file.exec| W[ucode worker]
    W --> UCI[(UCI config)]
    W --> UBUS[ubus: iwinfo, network]
```

---

## Source layout

```
src/
├── etc/init.d/easy_setup              # procd glue only (start/stop/reload)
└── usr/
    ├── libexec/
    │   ├── easy-setup-service.uc      # service owner: asset unpack, capability cache, reload
    │   └── easy-setup-migrate.uc      # one-time upgrade owner; embedded in preinst
    ├── share/
    │   ├── luci/menu.d/luci-app-easy-setup.json    # tab registration
    │   ├── rpcd/
    │   │   ├── acl.d/luci-app-easy-setup.json      # ubus + UCI permission lists
    │   │   └── ucode/easy_setup.uc                 # rpcd plugin: argument validation, dispatch
    │   └── ucode/
    │       ├── easy_setup/
    │       │   ├── backend.uc         # business logic: all easy_setup.* methods
    │       │   ├── worker.uc          # isolated worker started via file.exec
    │       │   ├── transactions.uc    # staged apply / confirm / rollback
    │       │   ├── connectivity.uc    # reachability probe after apply
    │       │   ├── migration.uc       # fail-closed runtime migration gate
    │       │   └── util.uc            # shared primitives (fs only, no uci/ubus)
    │       └── luci/template/easy_setup/
    │           ├── _nav.ut            # shared navigation (Internet + Wireless dropdown)
    │           ├── wan.ut             # Internet page
    │           ├── radio.ut           # Radio page
    │           ├── aps.ut             # Access Points page
    │           ├── guest.ut           # Guest page
    │           └── smart_ap.ut        # Smart AP page
    └── www/luci-static/resources/view/easy_setup/
        ├── common.js                  # ubus wrapper, helpers shared by all pages
        ├── wan.js  wan.css            # Internet page logic + styles
        ├── radio.js  radio.css
        ├── aps.js  aps.css
        ├── guest.js  guest.css
        └── smart_ap.js  smart_ap.css

Makefile                               # package install rules, preinst/postinst hooks
```

## Request path

The LuCI page calls a method on the `easy_setup.*` ubus object. `rpcd/ucode/easy_setup.uc` validates the arguments and spawns `worker.uc` with `file.exec`; the worker builds a fresh UCI cursor against the file, hands it to `backend.uc`, and stages only the deltas. The plugin never touches UCI directly — that is the trust boundary between a LuCI session and a root worker.

## API surface

`easy_setup.*` exposes 34 ubus methods:

- **read (16)** — `get_config`, `get_ap_config`, `get_radio_config`, `get_radio_capabilities`, `get_channels`, `get_wan_devices`, `get_smart_ap_config`, `get_guest_config`, `get_apply_status`, `get_wisp_config`, `status_wan`, `status_wireless`, `status_guest`, `probe_connectivity`, `scan_aps`, `verify_wisp`
- **write (18)** — `save_wan`, `save_wireless`, `save_offload`, `save_pkt_steering`, `save_smart_ap`, `save_radio_enabled`, `save_guest`, `save_wisp`, `delete_iface`, `delete_smart_ap`, `delete_guest_band`, `delete_wisp`, `reconnect_wan`, `fix_guest_dependencies`, `apply_changes`, `confirm_changes`, `rollback_changes`, `discard_changes`

The permission split lives in `src/usr/share/rpcd/acl.d/luci-app-easy-setup.json`.

## Asset pipeline

Page scripts and styles ship gzipped: the Makefile compresses `src/www/.../easy_setup/*` with `gzip -9n`. The `.gz` files stay on flash in `/www/luci-static/resources/view/easy_setup/`; at start the service expands them into RAM (`/tmp/luci-static/resources/view/easy_setup/`) and symlinks them back into the served directory. Edit the sources under `src/`, never the unpacked copies in `/tmp`.

## Editing guide

| To change | Edit |
|---|---|
| A form field or panel | the matching `.ut` template + its `.js` |
| A save/apply behaviour | `backend.uc` (the `methods.*` entry) |
| The apply/confirm/rollback cycle | `transactions.uc` |
| Permissions for a new method | `acl.d/luci-app-easy-setup.json` + the `signatures` table in `easy_setup.uc` |

---

Back to the [main README](README.md).
