# ColorOS-Wireless-ADB-Fix — Khắc phục lỗi crash Gỡ lỗi không dây trên ColorOS 12 (Không cần Root)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Android](https://img.shields.io/badge/Android-12%20(API%2031)-green.svg)](README.vi.md)
[![Root](https://img.shields.io/badge/Root-Not%20Required-brightgreen.svg)](README.vi.md)
[![Method](https://img.shields.io/badge/Method-ADB%20%7C%20Shizuku-orange.svg)](README.vi.md)

[English](README.md) | [Tiếng Việt](README.vi.md)

Phân tích nguyên nhân gốc và giải pháp **không cần root, lưu bền vững** cho lỗi trên một số máy OPPO / ColorOS 12 khiến **SystemUI bị crash** và tự tắt ngay khi bật **Gỡ lỗi không dây (Wireless Debugging)**.

---

## Mục lục

- [Mô tả lỗi](#mô-tả-lỗi)
- [Nguyên nhân gốc](#nguyên-nhân-gốc)
- [Cơ chế khắc phục](#cơ-chế-khắc-phục)
- [Hướng dẫn sử dụng](#hướng-dẫn-sử-dụng)
  - [Cách 1: Chạy script PowerShell tự động (Windows + ADB)](#cách-1-chạy-script-powershell-tự-động-windows--adb)
  - [Cách 2: Chạy trực tiếp trên điện thoại qua Shizuku + Termux (Không cần PC)](#cách-2-chạy-trực-tiếp-trên-điện-thoại-qua-shizuku--termux-không-cần-pc)
  - [Cách 3: Lệnh nhanh một dòng](#cách-3-lệnh-nhanh-một-dòng)
- [Môi trường đã kiểm chứng](#môi-trường-đã-kiểm-chứng)
- [Giới hạn & Lưu ý bảo mật](#giới-hạn--lưu-ý-bảo-mật)
- [Thu hồi danh sách mạng tin cậy](#thu-hồi-danh-sách-mạng-tin-cậy)
- [Giấy phép](#giấy-phép)

---

## Mô tả lỗi

Khi bật **Cài đặt → Tùy chọn nhà phát triển → Gỡ lỗi không dây** trên một số máy OPPO / ColorOS 12 chưa root khi đang kết nối mạng Wi-Fi mới, `com.android.systemui` lập tức văng lỗi và công tắc tự bật trở về tắt.

Log lỗi ghi nhận trong `dumpsys dropbox` (`system_app_crash`):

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

## Nguyên nhân gốc

Qua kiểm tra trực tiếp `services.jar` và các tệp cấp quyền trên máy:

1. **SystemUI gửi broadcast `CLOSE_SYSTEM_DIALOGS` khi mở hộp thoại xác nhận Wi-Fi**
   Khi bật Gỡ lỗi không dây trên một mạng Wi-Fi chưa được tin cậy, `AdbDebuggingManager$AdbDebuggingHandler.verifyWifiNetwork(bssid, ssid)` gọi `com.android.systemui/.wifi.WifiDebuggingActivity` để hỏi người dùng cho phép mạng Wi-Fi đó. Trong `onStart()`, Activity này gửi broadcast `android.intent.action.CLOSE_SYSTEM_DIALOGS`.
2. **Thiếu khai báo priv-app permission cho `/product/priv-app/SystemUI_new`**
   Trên Android 12 (`targetSdk=31`), `ActivityTaskManagerService.checkCanCloseSystemDialogs()` bắt buộc ứng dụng gọi broadcast này phải được cấp quyền `android.permission.BROADCAST_CLOSE_SYSTEM_DIALOGS` (`signature|privileged|recents`).
   Dù `/system_ext/etc/permissions/com.android.systemui.xml` có quyền này, OPPO lại đặt `SystemUI_new.apk` tại phân vùng `/product/priv-app/SystemUI_new/` và tệp `/product/etc/permissions/privapp-permissions-oplus.xml` lại **bỏ sót** `BROADCAST_CLOSE_SYSTEM_DIALOGS` trong khối `<privapp-permissions package="com.android.systemui">`. Vì vậy `SystemUI` không được cấp quyền này.
3. **Không thể cấp trực tiếp qua `pm grant` hay `am compat` nếu không root**
   - `BROADCAST_CLOSE_SYSTEM_DIALOGS` thuộc mức `signature|privileged|recents`, không phải runtime permission nên `pm grant` không cấp được.
   - Compat flag `LOCK_DOWN_CLOSE_SYSTEM_DIALOGS` (`174664365`) không có cờ `overridable`, và `OverrideValidatorImpl` không cho phép ghi đè trên bản build `user/release-keys`.

---

## Cơ chế khắc phục

Cả **ADB shell** lẫn **Shizuku (`uid=2000`, `com.android.shell`)** đều đã có sẵn quyền `android.permission.MANAGE_DEBUGGING`.

Theo mã bytecode trong `framework.jar` (`IAdbManager$Stub`) và `services.jar` (`AdbService` / `AdbDebuggingManager`):

1. Gọi `IAdbManager.allowWirelessDebugging(true, bssid)` (Binder transaction `4` trên Android 12) sẽ thêm BSSID hiện tại vào `mAdbKeyStore.addTrustedNetwork(bssid)` và lưu xuống `AdbKeyStore` (hiển thị trong `dumpsys adb` mục `keystore=`).
2. Khi bật Gỡ lỗi không dây trên mạng Wi-Fi đó về sau, `verifyWifiNetwork()` kiểm tra `mAdbKeyStore.isTrustedNetwork(bssid)` trả về `true` → **bỏ qua hoàn toàn `WifiDebuggingActivity`** và mở cổng gỡ lỗi không dây bình thường, không gây crash SystemUI.

> **Lưu ý quan trọng:**
> Trong `AdbDebuggingHandler.handleMessage()` (`MSG_ADB_ALLOW_WIFI`), hệ thống sẽ thoát sớm và **không lưu BSSID** nếu `mAdbWifiEnabled` đang là `true`. Vì vậy bắt buộc phải đặt `adb_wifi_enabled` về `0` trước khi gọi `service call adb 4 i32 1 s16 <bssid>`.

---

## Hướng dẫn sử dụng

### Yêu cầu
- **Qua PC:** Bật Gỡ lỗi USB (USB Debugging) một lần + có `adb` (Android Platform-Tools).
- **Ngay trên điện thoại (không cần PC):** Đã bật [Shizuku](https://shizuku.rikka.app/) + cài [Termux](https://termux.dev/) và xuất tệp `rish` (*Shizuku → Sử dụng Shizuku trong ứng dụng terminal → Xuất tệp*).
- Điện thoại đang kết nối mạng Wi-Fi muốn tin cậy.

### Cách 1: Chạy script PowerShell tự động (Windows + ADB)

Dùng [`scripts/fix-wireless-adb.ps1`](scripts/fix-wireless-adb.ps1):

```powershell
# Xem trước BSSID tự nhận diện và các lệnh sẽ chạy (không thay đổi hệ thống)
.\scripts\fix-wireless-adb.ps1 -DryRun

# Thêm tin cậy cho Wi-Fi hiện tại và bật Gỡ lỗi không dây
.\scripts\fix-wireless-adb.ps1

# Thêm tin cậy và kiểm tra tắt/bật lại (kèm kiểm tra log crash)
.\scripts\fix-wireless-adb.ps1 -VerifyToggle

# Chỉ định serial thiết bị hoặc nhập BSSID thủ công nếu cần
.\scripts\fix-wireless-adb.ps1 -Serial DEVICE_SERIAL -Bssid aa:bb:cc:dd:ee:ff
```

### Cách 2: Chạy trực tiếp trên điện thoại qua Shizuku + Termux (Không cần PC)

Chép tệp [`scripts/trust-current-wifi.sh`](scripts/trust-current-wifi.sh) vào điện thoại và chạy qua `rish`:

```sh
# Chạy thử không thay đổi hệ thống
sh trust-current-wifi.sh --dry-run

# Chạy thực tế qua Shizuku (rish)
./rish -c "sh /sdcard/Download/trust-current-wifi.sh"
```

Nếu dùng phiên bản Android khác có số transaction Binder khác, có thể truyền qua biến môi trường `ALLOW_TX_CODE` và `PORT_TX_CODE`:

```sh
ALLOW_TX_CODE=4 PORT_TX_CODE=10 sh trust-current-wifi.sh
```

### Cách 3: Lệnh nhanh một dòng

Chạy trong `adb shell` hoặc `rish`:

```sh
settings put global adb_wifi_enabled 0
BSSID=$(dumpsys wifi | sed -n 's/.*mWifiInfo.*BSSID: \([0-9a-fA-F:]*\).*/\1/p' | head -n 1)
service call adb 4 i32 1 s16 "$BSSID"
```

---

## Môi trường đã kiểm chứng

| Thành phần | Thông số |
| :--- | :--- |
| **Thiết bị** | OPPO CPH2339 (`OP52F3L1`) |
| **Hệ điều hành / ROM** | Android 12 (API 31), ColorOS 12 (`CPH2339_11_F.99`, `user/release-keys`) |
| **Trạng thái bảo mật** | Không root, khóa bootloader (`ro.boot.flash.locked=1`), SELinux `Enforcing` |
| **Quyền thực thi** | ADB / Shizuku tiêu chuẩn (`uid=2000`, `shell` có `MANAGE_DEBUGGING`) |
| **Kết quả** | Lưu BSSID vào `AdbKeyStore`; bật/tắt `adb_wifi_enabled` (`0` ↔ `1`) mở cổng thành công, không phát sinh `system_app_crash` mới |

---

## Giới hạn & Lưu ý bảo mật

- **Lưu theo từng BSSID:** Android lưu danh sách tin cậy theo địa chỉ MAC của điểm phát Wi-Fi (**BSSID**), không phải tên Wi-Fi (SSID). Khi sang bộ phát Wi-Fi mới, chuyển băng tần khác (2.4 GHz ↔ 5 GHz có BSSID khác) hoặc dùng điểm phát di động mới, cần chạy lại 1 lần cho BSSID mới.
- **Không làm yếu xác thực ghép nối:** Lệnh này chỉ đánh dấu mạng Wi-Fi được phép mở cổng ADB không dây; máy tính/ứng dụng kết nối vào vẫn bắt buộc phải có khóa RSA hợp lệ đã được ghép nối/cấp quyền.

---

## Thu hồi danh sách mạng tin cậy

Để xóa toàn bộ thiết bị đã ủy quyền và danh sách BSSID Wi-Fi tin cậy:

- Vào **Cài đặt → Tùy chọn nhà phát triển → Thu hồi ủy quyền gỡ lỗi USB** (gọi `IAdbManager.clearDebuggingKeys()`, xóa sạch `AdbKeyStore`).

---

## Giấy phép

Phát hành theo [Giấy phép MIT](LICENSE).
