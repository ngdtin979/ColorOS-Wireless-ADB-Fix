# ColorOS-Wireless-ADB-Fix — Zero-Root Fix for ColorOS 12 Wireless Debugging Crash

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Android](https://img.shields.io/badge/Android-12%20(API%2031)-green.svg)](README.md)
[![Root](https://img.shields.io/badge/Root-Not%20Required-brightgreen.svg)](README.md)
[![Method](https://img.shields.io/badge/Method-ADB%20%7C%20Shizuku-orange.svg)](README.md)

[English](README.md) | [Tiếng Việt](README.vi.md)

A diagnostic breakdown and **zero-root, persistent workaround** for an OPPO / ColorOS 12 firmware bug where enabling **Wireless Debugging** crashes `com.android.systemui` immediately and snaps the toggle back off.

---

## Table of Contents

- [Problem Overview](#problem-overview)
- [Root Cause Analysis](#root-cause-analysis)
- [How the Workaround Works](#how-the-workaround-works)
- [Quick Start](#quick-start)
  - [Option 1: Automated PowerShell Script (Windows + ADB)](#option-1-automated-powershell-script-windows--adb)
  - [Option 2: On-Device via Shizuku + Termux (No PC Required)](#option-2-on-device-via-shizuku--termux-no-pc-required)
  - [Option 3: Minimal One-Liner](#option-3-minimal-one-liner)
- [Tested Environment](#tested-environment)
- [Limitations & Security Notes](#limitations--security-notes)
- [Revoking Trusted Networks](#revoking-trusted-networks)
- [License](#license)

---

## Problem Overview

When toggling **Developer Options → Wireless Debugging** on certain unrooted OPPO / ColorOS 12 stock ROMs while connected to a new Wi-Fi network, SystemUI crashes and the Wireless Debugging switch resets to OFF.

Inspecting `dumpsys dropbox` (`system_app_crash`) reveals the exact fatal exception:

```text
Process: com.android.systemui
Package: com.android.systemui v121000 (12.10.00)
Build: OPPO/CPH2339T2/OP52F3L1:12/SP1A.210812.016/...:user/release-keys

java.lang.SecurityException: Permission Denial: android.intent.action.CLOSE_SYSTEM_DIALOGS broadcast from com.android.systemui (pid=..., uid=10082) requires android.permission.BROADCAST_CLOSE_SYSTEM_DIALOGS.
    at android.os.Parcel.createExceptionOrNull(Parcel.java:2471)
    ...
    at com.android.systemui.wifi.WifiDebuggingActivity.onStart(WifiDebuggingActivity.java:180)
```

---

## Root Cause Analysis

Disassembling `services.jar` and inspecting the ROM's permission configuration on-device uncovered why the crash happens and why standard non-root permission commands cannot fix `SystemUI` directly:

1. **SystemUI broadcasts `CLOSE_SYSTEM_DIALOGS` on prompt startup**
   When Wireless Debugging is turned on over an untrusted Wi-Fi AP, `AdbDebuggingManager$AdbDebuggingHandler.verifyWifiNetwork(bssid, ssid)` launches `com.android.systemui/.wifi.WifiDebuggingActivity` to display the *"Allow wireless debugging on this network?"* prompt. In `onStart()`, `WifiDebuggingActivity` broadcasts `android.intent.action.CLOSE_SYSTEM_DIALOGS`.
2. **Missing priv-app allowlist entry for `/product/priv-app/SystemUI_new`**
   On Android 12 (`targetSdk=31`), `ActivityTaskManagerService.checkCanCloseSystemDialogs()` enforces `android.permission.BROADCAST_CLOSE_SYSTEM_DIALOGS` (`protectionLevel: signature|privileged|recents`).
   Although `/system_ext/etc/permissions/com.android.systemui.xml` lists `BROADCAST_CLOSE_SYSTEM_DIALOGS`, OPPO placed `SystemUI_new.apk` in `/product/priv-app/SystemUI_new/`, and `/product/etc/permissions/privapp-permissions-oplus.xml` omits `BROADCAST_CLOSE_SYSTEM_DIALOGS` from the `<privapp-permissions package="com.android.systemui">` block. As a result, `com.android.systemui` never receives `BROADCAST_CLOSE_SYSTEM_DIALOGS: granted=true`.
3. **Why `pm grant` and `am compat` cannot bypass it without root**
   - `BROADCAST_CLOSE_SYSTEM_DIALOGS` is a `signature|privileged|recents` permission (not runtime/dangerous), so `pm grant` cannot grant it.
   - Compat change `LOCK_DOWN_CLOSE_SYSTEM_DIALOGS` (`174664365`) is not marked `overridable` in `PlatformCompat`, and `OverrideValidatorImpl.getOverrideAllowedStateInternal()` rejects non-overridable overrides on `user/release-keys` builds.

---

## How the Workaround Works

Both **ADB shell** and **Shizuku (`uid=2000`, `com.android.shell`)** already hold `android.permission.MANAGE_DEBUGGING`.

Inspecting `android.debug.IAdbManager$Stub`, `AdbService.allowWirelessDebugging(boolean, String)`, and `AdbDebuggingManager$AdbDebuggingHandler` in `framework.jar` and `services.jar` shows:

1. Calling `IAdbManager.allowWirelessDebugging(true, bssid)` (Binder transaction `4` on Android 12) invokes `mAdbKeyStore.addTrustedNetwork(bssid)` and persists the AP's BSSID in `AdbKeyStore` (stored in `/data/misc/adb/adb_temp_keys.xml`, visible under `dumpsys adb` `keystore=`).
2. Whenever Wireless Debugging is later enabled on that Wi-Fi network, `AdbDebuggingHandler.verifyWifiNetwork()` calls `mAdbKeyStore.isTrustedNetwork(bssid)` → returns `true` → **skips launching `WifiDebuggingActivity` completely** and starts the ADB TLS daemon without crashing SystemUI.

> **Important Implementation Detail:**
> In `AdbDebuggingHandler.handleMessage()` (`MSG_ADB_ALLOW_WIFI`), Android checks `mAdbWifiEnabled` first and **returns early without adding the BSSID** if Wireless Debugging is already enabled. Therefore, `settings get global adb_wifi_enabled` **must be `0`** before calling `service call adb 4 i32 1 s16 <bssid>`.

---

## Quick Start

### Prerequisites

- **From PC:** USB Debugging enabled once + `adb` (Android Platform-Tools).
- **On Device (no PC):** [Shizuku](https://shizuku.rikka.app/) running + [Termux](https://termux.dev/) with `rish` exported (*Shizuku → Use Shizuku in terminal apps → Export files*).
- Phone connected to the target Wi-Fi network.

### Option 1: Automated PowerShell Script (Windows + ADB)

Clone the repository and run [`scripts/fix-wireless-adb.ps1`](scripts/fix-wireless-adb.ps1):

```powershell
# Preview detected Wi-Fi BSSID and planned commands
.\scripts\fix-wireless-adb.ps1 -DryRun

# Trust the current Wi-Fi BSSID and enable Wireless Debugging
.\scripts\fix-wireless-adb.ps1

# Trust and verify an OFF -> ON toggle with dropbox crash check
.\scripts\fix-wireless-adb.ps1 -VerifyToggle

# Specify a device serial or custom BSSID if needed
.\scripts\fix-wireless-adb.ps1 -Serial DEVICE_SERIAL -Bssid aa:bb:cc:dd:ee:ff
```

### Option 2: On-Device via Shizuku + Termux (No PC Required)

Push or copy [`scripts/trust-current-wifi.sh`](scripts/trust-current-wifi.sh) to your device (or run via `rish`):

```sh
# Dry run
sh trust-current-wifi.sh --dry-run

# Trust current Wi-Fi AP via Shizuku (rish)
./rish -c "sh /sdcard/Download/trust-current-wifi.sh"
```

If `service call adb` transaction numbers differ on another Android version, override them via `ALLOW_TX_CODE` and `PORT_TX_CODE` (check `IAdbManager$Stub` in `/system/framework/framework.jar`):

```sh
ALLOW_TX_CODE=4 PORT_TX_CODE=10 sh trust-current-wifi.sh
```

### Option 3: Minimal One-Liner

Run inside `adb shell` or `rish`:

```sh
settings put global adb_wifi_enabled 0
BSSID=$(dumpsys wifi | sed -n 's/.*mWifiInfo.*BSSID: \([0-9a-fA-F:]*\).*/\1/p' | head -n 1)
service call adb 4 i32 1 s16 "$BSSID"
```

---

## Tested Environment

| Field | Value |
| :--- | :--- |
| **Device** | OPPO CPH2339 (`OP52F3L1`) |
| **OS / Build** | Android 12 (API 31), ColorOS 12 (`CPH2339_11_F.99`, `user/release-keys`) |
| **Security State** | Unrooted, Locked Bootloader (`ro.boot.flash.locked=1`), SELinux `Enforcing` |
| **Privilege Level** | Standard ADB / Shizuku (`uid=2000`, `shell` with `MANAGE_DEBUGGING`) |
| **Observed Result** | `BSSID` saved to `AdbKeyStore`; `adb_wifi_enabled` toggles `0` ↔ `1` cleanly with active TLS port and zero new `system_app_crash` entries |

---

## Limitations & Security Notes

- **Per-BSSID trust:** Android keys trusted wireless networks by **AP BSSID** (router/band MAC address), not SSID name. When connecting to a new Wi-Fi router, dual-band AP (2.4 GHz vs 5 GHz), or mobile hotspot for the first time, run the script once for that new BSSID.
- **Router MAC changes:** If an access point swaps hardware or rotates BSSID, re-run the script once.
- **No weakening of key auth:** Trusting a Wi-Fi AP only marks that network as allowed to start the ADB-over-Wi-Fi listener — pairing/authorized RSA public keys are still required for any client to connect.

---

## Revoking Trusted Networks

To clear all saved ADB authorizations and trusted Wi-Fi BSSIDs:

1. Open **Settings → Developer Options → Wireless Debugging** and remove individual entries if accessible, **or**
2. Tap **Revoke USB debugging authorizations** (which invokes `IAdbManager.clearDebuggingKeys()` and clears `AdbKeyStore`, including trusted Wi-Fi networks).

---

## License

This project is licensed under the [MIT License](LICENSE).
