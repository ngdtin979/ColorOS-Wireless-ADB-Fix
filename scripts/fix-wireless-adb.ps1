<#
.SYNOPSIS
    Zero-root workaround for the OPPO / ColorOS 12 Wireless Debugging SystemUI crash.

.DESCRIPTION
    On affected ColorOS 12 builds, enabling Wireless Debugging on an untrusted Wi-Fi
    network launches com.android.systemui/.wifi.WifiDebuggingActivity, which crashes
    with SecurityException (missing BROADCAST_CLOSE_SYSTEM_DIALOGS).

    This script pre-trusts the connected Wi-Fi BSSID via IAdbManager.allowWirelessDebugging
    (requiring only ADB or Shizuku shell privileges / MANAGE_DEBUGGING) so Android skips
    launching WifiDebuggingActivity altogether.

.PARAMETER Serial
    Optional ADB device serial (-s). Required when multiple devices are connected.

.PARAMETER Bssid
    Optional Wi-Fi AP BSSID (aa:bb:cc:dd:ee:ff). Auto-detected from dumpsys wifi if omitted.

.PARAMETER AllowTransactionCode
    Binder transaction code for IAdbManager.allowWirelessDebugging (default: 4 on Android 12).

.PARAMETER PortTransactionCode
    Binder transaction code for IAdbManager.getAdbWirelessPort (default: 10 on Android 12).

.PARAMETER DryRun
    Detect the device and current Wi-Fi BSSID and print planned commands without making changes.

.PARAMETER VerifyToggle
    Toggle adb_wifi_enabled OFF -> ON after trusting the BSSID and check for new crashes.
#>
[CmdletBinding()]
param(
    [string]$Serial = "",
    [string]$Bssid = "",
    [int]$AllowTransactionCode = 4,
    [int]$PortTransactionCode = 10,
    [switch]$DryRun,
    [switch]$VerifyToggle
)

$ErrorActionPreference = "Stop"

function Invoke-Adb {
    <#
    .SYNOPSIS
        Executes an adb command targeting the selected device serial.
    #>
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$Arguments,
        [string]$TargetSerial = "",
        [switch]$IgnoreExitCode
    )

    $adbArgs = @()
    if (-not [string]::IsNullOrWhiteSpace($TargetSerial)) {
        $adbArgs += @("-s", $TargetSerial)
    }
    $adbArgs += $Arguments

    $previousErrorAction = $ErrorActionPreference
    $output = $null
    $exitCode = 1
    try {
        $ErrorActionPreference = "Continue"
        $output = & adb @adbArgs 2>&1
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorAction
    }

    $text = (($output | ForEach-Object { "$_" }) -join "`n").Trim()
    if (-not $IgnoreExitCode -and $exitCode -ne 0) {
        throw "adb $($adbArgs -join ' ') failed (exit $exitCode): $text"
    }
    return $text
}

function Get-TargetDeviceSerial {
    <#
    .SYNOPSIS
        Resolves and validates an authorized ADB device serial.
    #>
    param([string]$RequestedSerial)

    $previousErrorAction = $ErrorActionPreference
    $rawDevices = $null
    $devicesExitCode = 1
    try {
        $ErrorActionPreference = "Continue"
        $rawDevices = & adb devices 2>&1
        $devicesExitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorAction
    }

    $rawDevicesText = ($rawDevices | ForEach-Object { "$_" }) -join "`n"
    if ($devicesExitCode -ne 0) {
        throw "Failed to run 'adb devices': $rawDevicesText"
    }

    $entries = @()
    foreach ($line in ($rawDevicesText -split "`r?`n")) {
        if ($line -match '^\s*(\S+)\s+(device|unauthorized|offline|recovery|sideload|authorizing)\s*$') {
            $entries += [PSCustomObject]@{
                Serial = $Matches[1]
                State  = $Matches[2]
            }
        }
    }

    if ($entries.Count -eq 0) {
        throw "No ADB devices detected. Connect the phone via USB and enable USB debugging."
    }

    if (-not [string]::IsNullOrWhiteSpace($RequestedSerial)) {
        $match = $entries | Where-Object { $_.Serial -eq $RequestedSerial } | Select-Object -First 1
        if (-not $match) {
            throw "Device '$RequestedSerial' not found in 'adb devices'."
        }
        if ($match.State -ne "device") {
            throw "Device '$RequestedSerial' is in state '$($match.State)' (expected 'device')."
        }
        return $match.Serial
    }

    $authorized = @($entries | Where-Object { $_.State -eq "device" })
    if ($authorized.Count -eq 0) {
        $states = ($entries | ForEach-Object { "$($_.Serial) ($($_.State))" }) -join ", "
        throw "No authorized ADB device ready: $states. Accept the USB debugging prompt on the phone."
    }
    if ($authorized.Count -gt 1) {
        $list = ($authorized | ForEach-Object { $_.Serial }) -join ", "
        throw "Multiple authorized devices connected ($list). Specify one with -Serial <id>."
    }

    return $authorized[0].Serial
}

function Test-ValidBssid {
    <#
    .SYNOPSIS
        Validates that a string is a non-placeholder Wi-Fi AP BSSID.
    #>
    param([string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return $false
    }
    if ($Value -notmatch '^([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}$') {
        return $false
    }
    $lower = $Value.ToLowerInvariant()
    return ($lower -ne "00:00:00:00:00:00" -and $lower -ne "02:00:00:00:00:00")
}

function Get-CurrentWifiAp {
    <#
    .SYNOPSIS
        Extracts the active Wi-Fi SSID and BSSID from dumpsys wifi.
    #>
    param([string]$TargetSerial)

    $wifiDump = Invoke-Adb -TargetSerial $TargetSerial -Arguments @("shell", "dumpsys wifi") -IgnoreExitCode
    foreach ($line in ($wifiDump -split "`r?`n")) {
        if ($line -match 'mWifiInfo\s+SSID:\s*(.+?),\s*BSSID:\s*([0-9a-fA-F:]+|<none>)') {
            return [PSCustomObject]@{
                Ssid  = $Matches[1].Trim()
                Bssid = $Matches[2].Trim()
            }
        }
    }

    return $null
}

function Get-WirelessAdbPort {
    <#
    .SYNOPSIS
        Queries IAdbManager.getAdbWirelessPort and decodes the active TCP port.
    #>
    param(
        [string]$TargetSerial,
        [int]$TxCode
    )

    $parcel = Invoke-Adb -TargetSerial $TargetSerial -Arguments @("shell", "service call adb $TxCode")
    if ($parcel -match 'Parcel\(\s*00000000\s+([0-9a-fA-F]{8})') {
        $hex = $Matches[1]
        if ($hex -eq "ffffffff" -or $hex -eq "00000000") {
            return $null
        }
        $port = [Convert]::ToInt32($hex, 16)
        if ($port -gt 0 -and $port -le 65535) {
            return $port
        }
    }
    return $null
}

function Get-WlanIpAddress {
    <#
    .SYNOPSIS
        Reads the device wlan0 IPv4 address if available.
    #>
    param([string]$TargetSerial)

    $ipOut = Invoke-Adb -TargetSerial $TargetSerial -Arguments @("shell", "ip -4 addr show wlan0") -IgnoreExitCode
    if ($ipOut -match 'inet\s+(\d+\.\d+\.\d+\.\d+)/') {
        return $Matches[1]
    }
    return $null
}

function Get-LatestSystemCrashLine {
    <#
    .SYNOPSIS
        Returns the latest system_app_crash timestamp line from dumpsys dropbox.
    #>
    param([string]$TargetSerial)

    $dropbox = Invoke-Adb -TargetSerial $TargetSerial -Arguments @("shell", "dumpsys dropbox") -IgnoreExitCode
    $crashes = @($dropbox -split "`r?`n" | Where-Object { $_ -match 'system_app_crash' })
    if ($crashes.Count -eq 0) {
        return ""
    }
    return $crashes[-1].Trim()
}

if (-not (Get-Command adb -ErrorAction SilentlyContinue)) {
    throw "'adb' was not found in PATH. Install Android Platform-Tools and add it to PATH."
}

$targetSerial = Get-TargetDeviceSerial -RequestedSerial $Serial
$sdkRaw = Invoke-Adb -TargetSerial $targetSerial -Arguments @("shell", "getprop ro.build.version.sdk")
[int]$sdkInt = 0
if ([int]::TryParse($sdkRaw, [ref]$sdkInt) -and $sdkInt -lt 30) {
    Write-Warning "Device reports Android SDK $sdkInt. Wireless Debugging (adb_wifi_enabled) was introduced in Android 11 (SDK 30)."
}

$detectedSsid = "<manual>"
if ([string]::IsNullOrWhiteSpace($Bssid)) {
    $wifiInfo = Get-CurrentWifiAp -TargetSerial $targetSerial
    if (-not $wifiInfo -or -not (Test-ValidBssid -Value $wifiInfo.Bssid)) {
        throw "Wi-Fi is not connected or BSSID could not be detected. Connect to Wi-Fi or pass -Bssid explicitly."
    }
    $targetBssid = $wifiInfo.Bssid.ToLowerInvariant()
    $detectedSsid = $wifiInfo.Ssid
} else {
    if (-not (Test-ValidBssid -Value $Bssid)) {
        throw "Invalid BSSID '$Bssid'. Expected format: aa:bb:cc:dd:ee:ff."
    }
    $targetBssid = $Bssid.ToLowerInvariant()
}

$currentWifiAdb = Invoke-Adb -TargetSerial $targetSerial -Arguments @("shell", "settings get global adb_wifi_enabled")
$wlanIp = Get-WlanIpAddress -TargetSerial $targetSerial

Write-Output "Target device : $targetSerial (SDK $sdkRaw)"
Write-Output "Wi-Fi AP      : $detectedSsid (BSSID: $targetBssid)"
Write-Output "Current state : adb_wifi_enabled=$currentWifiAdb"

if ($DryRun) {
    Write-Output ""
    Write-Output "[DryRun] Planned ADB commands:"
    if ($currentWifiAdb -ne "0") {
        Write-Output "  adb -s $targetSerial shell settings put global adb_wifi_enabled 0"
    }
    Write-Output "  adb -s $targetSerial shell service call adb $AllowTransactionCode i32 1 s16 $targetBssid"
    Write-Output "  adb -s $targetSerial shell settings get global adb_wifi_enabled"
    Write-Output "  adb -s $targetSerial shell service call adb $PortTransactionCode"
    exit 0
}

$baselineCrash = ""
if ($VerifyToggle) {
    $baselineCrash = Get-LatestSystemCrashLine -TargetSerial $targetSerial
}

# AdbDebuggingHandler returns early on MSG_ADB_ALLOW_WIFI when mAdbWifiEnabled is already true,
# so adb_wifi_enabled must be 0 before calling allowWirelessDebugging(true, bssid).
if ($currentWifiAdb -ne "0") {
    Write-Output "Resetting adb_wifi_enabled to 0 before registering trusted BSSID..."
    [void](Invoke-Adb -TargetSerial $targetSerial -Arguments @("shell", "settings put global adb_wifi_enabled 0"))
    Start-Sleep -Seconds 2
}

Write-Output "Trusting BSSID $targetBssid via IAdbManager.allowWirelessDebugging (tx=$AllowTransactionCode)..."
$allowParcel = Invoke-Adb -TargetSerial $targetSerial -Arguments @("shell", "service call adb $AllowTransactionCode i32 1 s16 $targetBssid")
if ($allowParcel -notmatch 'Parcel\(\s*00000000') {
    throw "Binder call failed: $allowParcel"
}

Start-Sleep -Seconds 2

$adbDump = Invoke-Adb -TargetSerial $targetSerial -Arguments @("shell", "dumpsys adb")
if ($adbDump -notmatch [regex]::Escape($targetBssid)) {
    throw "BSSID $targetBssid was not found in 'dumpsys adb' keystore output. Check -AllowTransactionCode."
}

$afterWifiAdb = Invoke-Adb -TargetSerial $targetSerial -Arguments @("shell", "settings get global adb_wifi_enabled")
if ($afterWifiAdb -ne "1") {
    throw "Expected adb_wifi_enabled=1 after trusting BSSID, got '$afterWifiAdb'."
}

$port = Get-WirelessAdbPort -TargetSerial $targetSerial -TxCode $PortTransactionCode
if (-not $port) {
    throw "Wireless Debugging enabled, but no active port was returned by 'service call adb $PortTransactionCode'."
}

if ($VerifyToggle) {
    Write-Output "Verifying OFF -> ON toggle..."
    [void](Invoke-Adb -TargetSerial $targetSerial -Arguments @("shell", "settings put global adb_wifi_enabled 0"))
    Start-Sleep -Seconds 2
    [void](Invoke-Adb -TargetSerial $targetSerial -Arguments @("shell", "settings put global adb_wifi_enabled 1"))
    Start-Sleep -Seconds 3

    $recheckState = Invoke-Adb -TargetSerial $targetSerial -Arguments @("shell", "settings get global adb_wifi_enabled")
    $recheckPort = Get-WirelessAdbPort -TargetSerial $targetSerial -TxCode $PortTransactionCode
    $latestCrash = Get-LatestSystemCrashLine -TargetSerial $targetSerial

    if ($recheckState -ne "1" -or -not $recheckPort) {
        throw "Toggle verification failed (adb_wifi_enabled=$recheckState, port=$recheckPort)."
    }
    if ($latestCrash -ne $baselineCrash -and -not [string]::IsNullOrEmpty($latestCrash)) {
        throw "New system_app_crash detected after toggle: $latestCrash"
    }
    $port = $recheckPort
    Write-Output "Toggle verification passed with zero new crashes."
}

$endpoint = if ($wlanIp) { "${wlanIp}:${port}" } else { "port ${port}" }
Write-Output "SUCCESS: BSSID $targetBssid is now trusted. Wireless Debugging active on $endpoint."
