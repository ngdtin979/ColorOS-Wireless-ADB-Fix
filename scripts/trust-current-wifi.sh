#!/system/bin/sh
# Trust the current Wi-Fi AP BSSID in AdbKeyStore to bypass the ColorOS 12
# SystemUI WifiDebuggingActivity crash (missing BROADCAST_CLOSE_SYSTEM_DIALOGS).
# Run inside Termux + Shizuku (rish) on the device, or via `adb shell`.

set -u

ALLOW_TX_CODE="${ALLOW_TX_CODE:-4}"
PORT_TX_CODE="${PORT_TX_CODE:-10}"
DRY_RUN=0
EXPLICIT_BSSID=""

usage() {
    cat <<'EOF'
Usage: trust-current-wifi.sh [OPTIONS] [BSSID]

Trust the current (or specified) Wi-Fi AP BSSID via IAdbManager.allowWirelessDebugging
so Wireless Debugging starts without launching SystemUI's WifiDebuggingActivity.

Options:
  -n, --dry-run   Detect current Wi-Fi BSSID and print planned commands without applying
  -h, --help      Show this help message

Environment variables:
  ALLOW_TX_CODE   Binder tx code for allowWirelessDebugging (default: 4)
  PORT_TX_CODE    Binder tx code for getAdbWirelessPort (default: 10)
EOF
}

is_positive_int() {
    case "$1" in
        ""|*[!0-9]*)
            return 1
            ;;
    esac
    [ "$1" -gt 0 ]
}

while [ $# -gt 0 ]; do
    case "$1" in
        -n|--dry-run)
            DRY_RUN=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        -*)
            printf 'Error: unknown option: %s\n' "$1" >&2
            exit 1
            ;;
        *)
            EXPLICIT_BSSID="$1"
            shift
            ;;
    esac
done

if ! is_positive_int "$ALLOW_TX_CODE" || ! is_positive_int "$PORT_TX_CODE"; then
    printf 'Error: ALLOW_TX_CODE and PORT_TX_CODE must be positive integers.\n' >&2
    exit 1
fi

validate_bssid() {
    case "$1" in
        00:00:00:00:00:00|02:00:00:00:00:00|"")
            return 1
            ;;
    esac
    printf '%s\n' "$1" | grep -Eq '^([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}$'
}

detect_bssid() {
    dumpsys wifi 2>/dev/null \
        | sed -n 's/.*mWifiInfo.*BSSID: \([0-9a-fA-F:]*\).*/\1/p' \
        | head -n 1
}

read_wireless_port() {
    parcel=$(service call adb "$PORT_TX_CODE" 2>/dev/null)
    hex=$(printf '%s\n' "$parcel" | sed -n 's/.*Parcel( *00000000 \([0-9a-fA-F]\{8\}\).*/\1/p' | head -n 1 | tr 'A-F' 'a-f')
    if [ -z "$hex" ] || [ "$hex" = "ffffffff" ] || [ "$hex" = "00000000" ]; then
        return 1
    fi
    port=$(printf '%d' "0x$hex" 2>/dev/null || true)
    if [ -z "$port" ] || [ "$port" -le 0 ] || [ "$port" -gt 65535 ]; then
        return 1
    fi
    printf '%d\n' "$port"
}

if [ -n "$EXPLICIT_BSSID" ]; then
    BSSID=$(printf '%s' "$EXPLICIT_BSSID" | tr 'A-F' 'a-f')
else
    BSSID=$(detect_bssid | tr 'A-F' 'a-f')
fi

if ! validate_bssid "$BSSID"; then
    printf 'Error: valid Wi-Fi BSSID not found (got "%s"). Connect to Wi-Fi or pass BSSID explicitly.\n' "$BSSID" >&2
    exit 1
fi

CURRENT_STATE=$(settings get global adb_wifi_enabled 2>/dev/null | tr -d '\r')
printf 'Detected BSSID    : %s\n' "$BSSID"
printf 'adb_wifi_enabled  : %s\n' "${CURRENT_STATE:-unknown}"

if [ "$DRY_RUN" -eq 1 ]; then
    printf '\n[DryRun] Planned commands:\n'
    if [ "$CURRENT_STATE" != "0" ]; then
        printf '  settings put global adb_wifi_enabled 0\n'
    fi
    printf '  service call adb %s i32 1 s16 %s\n' "$ALLOW_TX_CODE" "$BSSID"
    printf '  settings get global adb_wifi_enabled\n'
    printf '  service call adb %s\n' "$PORT_TX_CODE"
    exit 0
fi

# AdbDebuggingHandler ignores MSG_ADB_ALLOW_WIFI if mAdbWifiEnabled is already true.
if [ "$CURRENT_STATE" != "0" ]; then
    printf 'Resetting adb_wifi_enabled to 0 first...\n'
    settings put global adb_wifi_enabled 0
    sleep 2
fi

printf 'Adding %s to trusted wireless debugging networks...\n' "$BSSID"
RESULT=$(service call adb "$ALLOW_TX_CODE" i32 1 s16 "$BSSID" 2>&1)
if ! printf '%s\n' "$RESULT" | grep -Eq 'Parcel\([[:space:]]*00000000'; then
    printf 'Error: binder transaction failed: %s\n' "$RESULT" >&2
    exit 1
fi

sleep 2

ADB_DUMP=$(dumpsys adb 2>/dev/null || true)
if ! printf '%s\n' "$ADB_DUMP" | grep -qiF "$BSSID"; then
    printf 'Error: BSSID %s was not found in dumpsys adb keystore output.\n' "$BSSID" >&2
    exit 1
fi

NEW_STATE=$(settings get global adb_wifi_enabled 2>/dev/null | tr -d '\r')
if [ "$NEW_STATE" != "1" ]; then
    printf 'Error: adb_wifi_enabled stayed "%s" instead of 1.\n' "$NEW_STATE" >&2
    exit 1
fi

PORT=$(read_wireless_port || true)
IP=$(ip -4 addr show wlan0 2>/dev/null | sed -n 's/.*inet \([0-9.]*\)\/.*/\1/p' | head -n 1)

if [ -n "$PORT" ]; then
    if [ -n "$IP" ]; then
        printf 'SUCCESS: BSSID %s trusted. Wireless Debugging active on %s:%s\n' "$BSSID" "$IP" "$PORT"
    else
        printf 'SUCCESS: BSSID %s trusted. Wireless Debugging active on port %s\n' "$BSSID" "$PORT"
    fi
else
    printf 'SUCCESS: BSSID %s trusted (adb_wifi_enabled=1).\n' "$BSSID"
fi
