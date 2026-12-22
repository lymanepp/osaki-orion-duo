# Osaki Orion Duo 4D — Technical Reference and Reverse-Engineering Notes

**Last updated:** December 22, 2026  
**Subject:** Osaki 4D Orion Duo massage chair (observations from one unit)
**Status:** Solved on the chair. `btauto.sh` is installed and starts at boot; it turns Bluetooth on with chair power and off at shutdown. Home Assistant is not involved.

## 1. Executive summary

The original problem is that the chair's Bluetooth audio device, **4D Orion**, remains connected to a phone after the chair is turned off through its controller. This can leave Android media audio routed to the chair long after a massage ends.

The investigation has uncovered a substantially better potential solution than a phone-side workaround:

- The chair's embedded Android controller is accessible locally on TCP port **5555** through unauthenticated root ADB.
- The controller uses an Allwinner A33 platform, Android 4.4.2, and a customized DNAKE native software stack.
- The main Bluetooth audio module appears to be independent of Android's Bluetooth stack. The Orion Duo manual identifies an ATS2853 Bluetooth module; Android's own Bluetooth setting was observed to be off.
- Static analysis of the actual chair APK, `SuperPad.apk`, identifies a dedicated hardware Bluetooth switch using command **0x69**.
- The APK communicates with the native control process over localhost UDP ports **10060 and 10061**.
- The native-settings UI emits the same command frame (`... 69 00 ...`) on both Bluetooth switch directions. It behaves as a toggle, not as separate ON/OFF commands.
- Live logcat confirms chair-specific `power:false-->true` and `power:true-->false` transitions, distinct from tablet screen actions (`logcat-ops-20261222.txt`).
- The main board reports power and Bluetooth state in a serial status frame about every 100 ms, which `dnake_control` writes to logcat (section 9.4).
- The original problem was reproduced: after power-off the chair sat idle with Bluetooth on and the phone stayed connected. Turning the switch off over ADB then disconnected the phone (section 9.5).
- The installed solution is a small shell script on the chair (section 12.0). The Home Assistant design in section 12.1 is an alternative that was not built.

### Evidence convention

- **Observed:** directly established from router DHCP, Nmap, ADB, or shell output.
- **Static:** identified in the uploaded APK or native executable by offline string/DEX inspection.
- **Documented:** manufacturer manual, module documentation, or other external reference.
- **Inferred:** plausible interpretation of evidence, not independently verified.
- **Pending:** requires a live test.

No direct protocol injections, GPIO writes, serial-port injections, firmware changes, or arbitrary binary execution were performed during the investigation. Live validation used the chair's normal controls, operated by the owner, and later simulated touches and key presses over ADB (`input`, `am start`). The ADB tests also wrote marker lines to logcat and created temporary screenshot and UI-dump files on `/sdcard`, which were removed. Root access was used for diagnostics by the owner. Addresses, serial numbers and other identifiers have been removed or replaced; `192.168.1.50` stands for the chair's address. Log captures cited below are not included in the repository.

## 2. Product and intended use

| Property | Value |
|---|---|
| Product | Osaki Orion Duo / 4D Orion Duo |
| Bluetooth audio name | `4D Orion` |
| Manufacturer ecosystem | Osaki / Xiamen Comfort Science & Technology Group (Ogawa / Easepal ecosystem) |
| Companion app | Osaki Home, Android package `com.osaki.osakihome` |
| AC power | 110–120 V, 60 Hz |
| Rated current | 2.3 A |
| Program timer options | 5, 10, 15, 20, 25, 30 minutes |
| Bluetooth module FCC ID | YMX-ATS2853 |
| Nominal chair weight | 275.6 lb |

The manufacturer's manual describes both controller-level power-off and a separate physical mains switch. The chair has a touchscreen controller, side controls, massage mechanisms, Bluetooth speakers, USB charging and wireless charging. Published chair dimensions differ among product pages and manual revisions; use the actual unit/manual for installation-clearance measurements.

The test setup was an Android phone and a chair on a home Wi-Fi network. The chair had previously been connected to the Internet, and a firmware update appears to have followed shortly afterwards.

## 3. Network identification

### 3.1 Finding the chair on the network

The chair gets its address by DHCP. In the router's device list, look for:

| Field | Value |
|---|---|
| Hostname | `android-` followed by 16 hexadecimal digits |
| Wi-Fi MAC prefix | `78:be:81` (FN-LINK Technology, the wireless module maker) |
| Open TCP port | 5555 |

Other Android devices can have the same hostname pattern and open port. Confirm with `adb shell pm list packages` and look for `com.dnake.ifationhome`. The README describes a scan.

The initial MAC lookup suggested an embedded wireless device. Subsequent ADB properties, Ogawa-specific configuration, and the APK's massage-chair functionality provide much stronger identification evidence.

Pings continue when the chair is turned off. Reachability therefore does not distinguish active operation from controller-level standby. The physical mains-off/unplug test was proposed but not documented as completed.

### 3.2 Nmap (December 22, 2026)

Command run from the router:

```sh
nmap -Pn -sV -p- -T3 192.168.1.50
```

| TCP port | State | Reported service | Actual owner / interpretation |
|---|---|---|---|
| 80 | Open | mini_httpd 1.19 (2003) | Embedded root-run HTTP server |
| 5555 | Open | Android Debug Bridge | `adbd`, confirmed root shell |
| 9800 | Open | Unrecognized binary service | `upgrade`, firmware update service |
| 9900 | Open | BusyBox telnetd | BusyBox with custom login executable |

The other 65,531 TCP ports were reported closed. The scan took 50.56 seconds and measured about 3.6 ms host latency. Port 9800 returned an 88-byte binary response starting with 0x03 for multiple probes. It is not a verified chair-control API and should not be probed with arbitrary commands.

Nmap's ADB identification reported name/model/device `v902`; service host information also reported `v900`.

### 3.3 Actual listening sockets

Derived from `busybox netstat -lntup`. PIDs are a point-in-time snapshot and will change after restarts.

| Protocol | Bind address | Port | Process |
|---|---|---:|---|
| TCP | 0.0.0.0 | 5555 | adbd (480) |
| TCP | 127.0.0.1 | 5037 | adbd (480) |
| TCP | 0.0.0.0 | 9800 | upgrade (586) |
| TCP | 127.0.0.1 | 13032, 13132 | dnake_talk (513) |
| TCP | :: | 80 | mini_httpd (461) |
| TCP | :: | 9900 | busybox (137) |
| UDP | 127.0.0.1 | 9800, 18000, 14032 | dnake_talk |
| UDP | 0.0.0.0 | 50001, 8302, 5060, 5068, 8400 | dnake_talk |
| UDP | 127.0.0.1 | 9803 | upgrade |
| UDP | 127.0.0.1 | 9804, **10060** | dnake_control (543) |
| UDP | 0.0.0.0 | 8300 | dnake_control |
| UDP | 127.0.0.1 | 9805 | dnake_media (572) |
| UDP | 127.0.0.1 | 9814 | monitor_smart (504) |
| UDP | IPv4-mapped loopback | 9801, **10061** | com.dnake.ifationhome (849) |
| UDP | IPv4-mapped loopback | 9833 | com.dnake.eSettings (832) |

The 10060/10061 pair is confirmed by the APK's port mapping, not merely inferred from adjacent values. The function of LAN-visible UDP 8300 remains unverified. Do not assume it is an exposed equivalent of the private chair protocol.

## 4. Hardware, operating system, and firmware

### 4.1 Hardware and software inventory

| Item | Observed value |
|---|---|
| SoC | Allwinner A33, quad-core Cortex-A7 |
| ABI | armeabi-v7a / armeabi |
| Architecture | armv7l |
| Board | exdroid |
| Platform | polaris / sun8i |
| Android product model, name, device | v902 |
| Custom model identifier | OG_6.95 |
| Android manufacturer property | softwinner |
| Android brand property | Allwinner |
| Build fingerprint | Allwinner/astar_y3/astar-y3:4.4.2/KVT49L/20150709:eng/test-keys |
| Android release/API | 4.4.2 KitKat / SDK 19 |
| Android build date | July 9, 2015 |
| Linux kernel | 3.4.39 #2648 SMP PREEMPT |
| Kernel build date | October 9, 2021, 17:34:48 CST |
| SDK tag | exdroid4.4.2_r2-a33-v1.0 |
| Firmware build type | eng / test-keys |
| Physical RAM | Probably 512 MiB; exact DRAM capacity not verified |
| Linux-visible RAM | 425,860 KiB (~415.9 MiB) |
| Internal flash | 7,634,944 KiB (~7.28 GiB, 8 GB class eMMC) |
| ZRAM device | 128 MiB block device; no active swap observed |
| Display | 1024 × 600 logical framebuffer/display |
| Display density and configured rotation | 160 dpi; rotation 270 |
| Battery | Reported 0%; AC-powered; physical battery presence unverified |
| System timezone | Asia/Shanghai |

The field `ro.model=OG_6.95` is explicitly set by the manufacturer's special initialization script. It is a customization identifier, not definitive proof of the exact controller hardware model or diagonal size.

### 4.2 Resource snapshot

From `/proc/meminfo`:

- MemTotal: 425,860 KiB
- MemFree: 139,080 KiB
- Buffers: 45,472 KiB
- Cached: 86,780 KiB
- SwapTotal: 0 KiB
- AnonPages: 101,728 KiB
- Slab: 20,208 KiB

The sample showed about 16% CPU activity (7% user, 9% system). There is sufficient apparent storage capacity for a small helper, but no helper should be installed until external read-only monitoring and local protocol options are tested. The Android runtime and its native services are memory-constrained by modern standards.

### 4.3 Storage layout

| Mounted partition | Size | Used | Available |
|---|---:|---:|---:|
| /system | 755.9 MiB | 442.4 MiB | 313.5 MiB |
| /cache | 503.9 MiB | 8.4 MiB | 495.6 MiB |
| /data (UDISK) | 5.1 GiB | 162.6 MiB | 4.9 GiB |
| /dnake/bin | 126.0 MiB | 31.6 MiB | 94.4 MiB |
| /dnake/cfg | 63.0 MiB | 4.0 MiB | 58.9 MiB |
| /dnake/data | 503.9 MiB | 8.4 MiB | 495.6 MiB |
| /mnt/shell/emulated | 5.1 GiB | 162.6 MiB | 4.9 GiB |

The last mount represents the same underlying emulated user storage, not extra space. The `/dnake/*` partitions separate native executables, device configuration and application data from the Android system.

Observed eMMC partitions (KiB block counts):

```text
mmcblk0       7634944
mmcblk0p1     5419008
mmcblk0p2       32768
mmcblk0p3           1
mmcblk0p5       16384
mmcblk0p6       16384
mmcblk0p7      786432
mmcblk0p8       16384
mmcblk0p9       32768
mmcblk0p10     524288
mmcblk0p11      16384
mmcblk0p12      16384
mmcblk0p13     131072
mmcblk0p14      65536
mmcblk0p15     524288
mmcblk0boot0     4096
mmcblk0boot1     4096
zram0          131072
```

### 4.4 Firmware chronology

| Layer | Evidence |
|---|---|
| Android base | July 2015 build properties |
| Kernel | October 2021 build string |
| Most DNAKE native files | September 27, 2023 modification timestamps |
| Native firmware version | `1.0.4_20250207_Release` (apparent February 7, 2025 release label) |
| APK user-interface version | Static version display string `V1.0.6`; APK also contains `1.0.6_V5000910060` |
| Selected native components/metadata | December 4, 2026 modification timestamps |

Files with December 4 timestamps include `monitor_smart`, `special_init.sh`, `sys_app.xml`, `sys_version.info`, and `sys_Alpha_count.info`, `sys_Beta_count.info`, `sys_RC_count.info`, `sys_RL_count.info`. The owner recalls an OTA update shortly after connecting the chair. This is consistent with a selective update of existing firmware components, but timestamps alone do not establish what was downloaded or when the code was written.

## 5. Root ADB and shell environment

Successfully executed from WSL2:

```sh
adb connect 192.168.1.50:5555
adb devices
adb -s 192.168.1.50:5555 shell id
```

Observed result:

```text
192.168.1.50:5555 device
uid=0(root) gid=0(root) context=u:r:adbd:s0
```

No interactive authorization was required. Android properties include `ro.adb.secure=0`, `ro.secure=0`, `ro.debuggable=1`, `service.adb.tcp.port=5555`.

Useful diagnostic commands (run in WSL2 or on the embedded shell as appropriate):

```sh
D=192.168.1.50:5555
adb -s "$D" shell getprop
adb -s "$D" shell pm list packages -f
adb -s "$D" shell dumpsys power
adb -s "$D" shell ps
adb -s "$D" shell busybox df -h
adb -s "$D" shell busybox free -m
adb -s "$D" shell busybox uname -a
adb -s "$D" shell busybox netstat -lntup
adb -s "$D" shell cat /proc/meminfo
```

The stock Android Toolbox `df -h` rejected -h and `free` was unavailable. Use BusyBox equivalents. `adb exec-out screencap -p` returned `error: closed` twice, likely old adbd compatibility. Capturing on the device and then pulling the PNG works:

```sh
adb -s "$D" shell screencap -p /sdcard/osaki-screen.png
adb -s "$D" pull /sdcard/osaki-screen.png .
adb -s "$D" shell rm /sdcard/osaki-screen.png
```

With the chair powered off, screenshots were black even though Android reported the screen on. The list of on-screen controls was still readable:

```sh
adb -s "$D" shell uiautomator dump /sdcard/osaki-ui.xml
adb -s "$D" pull /sdcard/osaki-ui.xml .
adb -s "$D" shell rm /sdcard/osaki-ui.xml
```

BusyBox on the chair has no `nc` applet, but `/system/xbin/nc` exists and supports UDP (`-u`).

## 6. DNAKE filesystem and processes

### 6.1 Application architecture

The system is not just Android. Its native Linux services supply hardware and device functionality while the Android UI interacts with them over local sockets.

| Executable / application | PID at observation | Role |
|---|---:|---|
| /var/bin/dnake_control | 543 | Native control, serial interface, GPIO, watchdog |
| /var/bin/dnake_media | 572 | General media services; exact chair role unverified |
| /var/bin/dnake_talk | 513 | Voice/communication stack, likely includes SIP |
| /var/bin/monitor_smart | 504 | Board services and Android application supervision |
| /var/bin/monitor | 462 | Likely native process supervisor |
| /var/bin/upgrade | 586 | Firmware updating |
| /var/bin/mini_httpd | 461 | Web server |
| /sbin/adbd | 480 | Android Debug Bridge |
| com.dnake.ifationhome | 849 | Massage chair UI |
| com.dnake.ifationhome:socket | 997 | Separate application socket process |
| com.dnake.eSettings | 832 | Board/system settings |
| /system/bin/busybox | 137 | Telnet daemon |

Native processes also share watchdog, input-event, and CPU-management descriptors. Those shared descriptors do not imply that each daemon directly controls every peripheral.

`dnake_control` owns:
- fd 14: `/dev/ttyS2`, read/write.
- fd 3: `/dev/gpio`, read/write.
- fd 10: `/dev/watchdog`, write-only.
- fd 12/13: `/dev/input/event0` and `/dev/input/event1`.
- UDP sockets and Android properties.

Available serial device nodes: `/dev/ttyS1` and `/dev/ttyS2`. No `/dev/ttyUSB*` was present, and `/proc/tty/driver/serial` was unavailable.

The open UART is strong evidence of a hardware communication link, but its electrical implementation and exact serial settings are not yet verified. The APK configures a virtual UART with fields named parity, speed, mode (speed value 4 is an enum, not necessarily a literal baud rate).

### 6.2 Native binaries and files

Persistent directory `/dnake/bin`; runtime copies under `/var/bin`.

| File | Size (bytes) | Notes |
|---|---:|---|
| dnake_control | 280,588 | ARM ELF, stripped |
| dnake_media | 3,982,440 | Media |
| dnake_nvs | 296,628 | General platform component; not observed running |
| dnake_talk | 9,400,696 | Communications |
| monitor_smart | 128,748 | ARM ELF, stripped; updated timestamp |
| monitor | 42,724 | Supervisory process |
| dmsg | 30,268 | ARM ELF, stripped; generic messaging utility |
| mini_httpd | 49,740 | Embedded web service |
| upgrade | 91,700 | Upgrade daemon |
| face | 3,176,892 | General platform component |
| wx_access | 4,168,724 | General platform component |
| curl | 3,470,172 | HTTP client |
| test_bin | 735,800 | Test utility; not run |
| login | 13,592 | Custom telnet login; authentication unverified |
| keep_alive.sh | 1,305 | Supervisor script |

Additional files/directories: auto_person.sh, auto_unit.sh, auto_wall.sh, board.xml, board_init.sh, ex_init.sh, httpd, init.rc, kill.txt, launcher.xml, limit, pointercal, prompt, ringtone, sn_cqc, special.xml, special_init.sh, sys_app.xml, sys_version.info, syscom.xml, release count files, wltlib.

`/dnake/cfg` was observed to contain `sys_lan.xml` (171 bytes) and lost+found. `/dnake/data` showed only lost+found. The runtime directory contains bin, etc, httpd, run, sbin. Web content itself has not yet been inventoried.

### 6.3 Initialization configuration

`board.xml`:

```xml
<board>
    <sys_mode>4</sys_mode>
    <sys_gpio>1</sys_gpio>
    <stk3x3x>1</stk3x3x>
    <rotary>0</rotary>
    <aht20>0</aht20>
    <irotary>0</irotary>
</board>
```

`special.xml`:

```xml
<sys><og>1</og></sys>
```

`special_init.sh` sets `ro.model OG_6.95`, sleeps 10 seconds, then sets the global NTP server to `cn.pool.ntp.org`.

`syscom.xml`:

```xml
<config><com>1</com></config>
```

`sys_app.xml`:

```xml
<sys>
    <apk1>
        <name>com.dnake.ifationhome</name>
        <url>com.dnake.ifationhome/com.dnake.ifationhome.service.CommonService</url>
        <msg>/ui/run</msg>
        <delay>10</delay>
        <reboot>5</reboot>
    </apk1>
</sys>
```

`launcher.xml` identifies `com.dnake.ifationhome` as the default application.

Startup sequence:
1. `init.rc` (a shell script despite its extension) sets SELinux permissive, remounts root read/write, initializes loopback, launches telnet and loads board drivers.
2. It loads sunxi watchdog/GPIO, CDC ACM, and video-buffer kernel modules; several camera driver loads are commented out.
3. It creates runtime directories, copies native executables and HTTP content from /dnake/bin, sets permissive mode bits, launches mini_httpd as root with CGI enabled, and starts monitor.
4. `ex_init.sh` invokes board-specific initialization and special initialization; a conditional gateway script is referenced.
5. `board_init.sh` copies monitor_smart and keep_alive.sh into /var/bin and launches the latter with monitor_smart as its target.
6. keep_alive.sh checks its process every ten seconds and attempts to restart stopped or missing software. Its presence discourages intrusive tracing and process suspension.
7. ADB is explicitly restarted with TCP port 5555.

`monitor_smart` includes board sensor, GPIO, UART, backlight, and application-supervisor paths. Its role is broader than a simple massage controller. The updated sys_app.xml and /ui/run path suggest monitoring of the Android UI's liveness.

## 7. Uploaded software evidence

Offline copies were supplied by the owner. The APK was inspected through its ZIP contents, strings and parsed DEX instructions; native ARM binaries were inspected through metadata and strings. No binaries were executed, and a complete Ghidra/JADX decompilation was not performed.

| Filename | SHA-256 |
|---|---|
| SuperPad.apk | `390186efaf4fd7cff929a371853592c814c533380b6d69f9ac8497fab28dc5e1` |
| dmsg | `5e6634fec41ee7bf24d11aa62961fea146b3e6166b7dc6d7f37785f6e2f07e25` |
| dnake_control | `8ab156efbeb22a8b200f7581448ca4117a05a92c48cbc6f9dee74190cb0a3078` |
| monitor_smart | `479aaeb895affda33aebbf78377a4ae1d4ec387d11ff2272a6e9a089c023558f` |

APK contains `classes.dex` (~8.6 MiB) and `classes2.dex` (~2.7 MiB), numerous massage-specific layout resources, AndroidX dependencies, and native GIF/logging/reflection libraries for several architectures.

Relevant installed application packages include:
- com.dnake.ifationhome — /system/app/SuperPad.apk
- com.dnake.eSettings — /system/app/eSettings.apk
- com.dnake.toolbar — /system/app/toolbar.apk
- com.dnake.producttest — /system/app/product_test.apk
- Standard Android packages: Bluetooth, Settings, Phone, Music, Browser, SystemUI, Launcher and providers.

The package name ifationhome originates in a broader DNAKE smart-home platform, but the actual uploaded APK is demonstrably a massage chair application. Its massage-specific code includes body detection, ache reporting, massage programs, airbag/roller controls, heat/light controls, advanced and customizable programs, user profiles, anti-clamp handling, error dialogs, updates and remote communications.

## 8. Internal messaging and chair protocol

### 8.1 Two layers of messaging

The generic DNAKE messaging utility `dmsg` contains strings indicating a localhost UDP protocol with text requests of the general form:

```text
POST /path MSG/1.0
```

and responses containing `MSG/1.0` and a status code. Generic components include /talk, /monitor, /upgrade, /control, /media, /dbus, /devices, /mqtt, /dnps, /ccp, /security, /smart, /apps, /settings, /exApp, /face.

The chair-specific protocol is a distinct path:

| Mapping in APK | UDP port |
|---|---:|
| /dnake_control | 10060 |
| /og_receive | 10061 |

`CommonService.initDmsg()` starts the /ui messaging service and a dedicated /og_receive listener. `initBaud()` configures the generic `/control/vt_uart/setup` path. Chair commands are encoded via `Encode` and sent to /dnake_control using `DmsgReceive.to()`.

Important nuance: although DmsgReceive.to() contains a constructed POST header string, the analyzed instructions appear to pass the raw encoded byte array to the DatagramPacket constructor; the constructed String is not used in that send path. **Verify this with a packet capture before assuming that a generic text DMSG request is equivalent to a chair-specific binary datagram.**

### 8.2 Relevant Java/Dalvik classes

Package prefix `com.dnake.ifationhome`:

| Class / method | Finding |
|---|---|
| ui.personal.view.NativeSettingView | Hardware Bluetooth control UI |
| NativeSettingView.lambda$initView$2$NativeSettingView | Stores the switch's checked Boolean locally, then calls setEvent(0x69, 0); it does not pass the checked state |
| NativeSettingView.setEvent | Builds two-byte command and sends broadcast |
| ui.personal.PersonalActivity.dealData | Decodes Bluetooth, speech and music status |
| service.CommonService.onStartCommand | Registers internal command broadcast receiver |
| CommonService$2.onReceive | Reads integer type and byte-array command |
| CommonService.lambda$sendCommand$3$CommonService | Selects encoder, logs frame, sends UDP |
| utils.Encode.sendToCenter | Encodes command identifier and parameter |
| utils.Encode.makeCommand | Frame construction, escaping, checksum |
| utils.Encode.computeSumCheck | Additive byte checksum |
| utils.dmsg.DmsgReceive | Port mapping and datagram send/receive |
| utils.dmsg.DmsgCache | Frame buffering, checksum and end detection |
| utils.dmsg.DMsgReceiveEvent | Dispatches received messages |
| service.handler.CmdHandler | Publishes received data to subscribers |
| ui.home.MainActivity.dealPower | Processes true chair power vs tablet screen behavior |
| ui.home.MainActivity.closeScreen | Calls Android goToSleep under conditions |
| utils.WakeTask | Wakes screen via Android mechanism |

The usual UI command broadcasts use action `com.dnake.ifationhome.ACTION_SEND_COMMAND`, with integer extra `type` and Java `byte[]` extra `command`. There is also an ACTION_SEND_BAUD receiver. Standard `am broadcast --eia` sends an integer array, not the required byte array; do not assume this works as a shortcut.

The `NativeSettingView.isBluetoothOpen` field is read to initialize the switch and written by the UI callback. The `NativeSettingView$1.onPropertyChanged` callback reads/writes that field for property binding. No controller-originated update to this field was found in the inspected DEX references. The UI Boolean is therefore not evidence of hardware-reported Bluetooth state. Use the status frame in section 9.4.

### 8.3 Native strings worth retaining

From `dnake_control`:
- /control/run, /control/debug, /control/power, /control/hooter, /control/led, /control/audio
- /control/vt_uart/setup, /control/io/sync, /control/reload
- /control/eth_wifi/read, /control/eth_wifi/write, /control/net/connectivity
- /sys/og, /ui/key/mcu, /ui/mcu/eio, /ui/mcu/adc
- /dev/ttyS2, /dev/ttyS3, /dev/ttyS5
- Numerous legacy intercom/security/elevator/network functions not necessarily relevant to this chair.

From `monitor_smart`:
- /board/sys_mode, /board/sys_gpio, /board/uart_1, /board/uart_2
- /ccp/uart/setup, /ccp/gpio/set, /ccp/gpio/get
- /ccp/backlight/enable, /ccp/sensor/als, /ccp/sensor/ps
- /ui/run, /ui/sensor/temp, /ui/sensor/humi
- /sys/apk%d/name, /sys/apk%d/url, /sys/apk%d/msg, /sys/apk%d/reboot
- /dev/ttyS1, /dev/ttyS5

A string's presence establishes that it exists in a binary, not that it is reachable, enabled, appropriate, or safe on this chair. Generic control paths should not be invoked experimentally.

## 9. Bluetooth subsystem and proposed solution

### 9.1 Android Bluetooth is not necessarily the audio Bluetooth

The chair's manual identifies FCC ID YMX-ATS2853. The ATS2853 is a standalone Bluetooth audio SoC capable of A2DP decoding. Android reported:

```text
settings get global bluetooth_on
0

service list | grep -i bluetooth
41 bluetooth_manager: [android.bluetooth.IBluetoothManager]
```

The `dumpsys bluetooth_manager` command returned no text. This is consistent with Android Bluetooth not being the audio endpoint. The decisive simultaneous test is to verify that the phone is connected to 4D Orion while Android reports 0. Comparing the actual phone-paired Bluetooth MAC with the Android Bluetooth MAC property would further corroborate separate hardware. It has not been documented as completed.

Android 4.4 historical Binder APIs contain enable/disable operations, but toggling this OS's Bluetooth is not the preferred solution. It could interfere with other features and may not affect the standalone audio radio.

### 9.2 Hardware Bluetooth control verified in bytecode

The APK has a native-settings switch named `sbBluetooth` and an internal Boolean `isBluetoothOpen`. Static inspection shows that the switch callback stores its checked Boolean in `isBluetoothOpen`, then calls `setEvent` with command identifier decimal 105 (`0x69`) and value `0`, regardless of the checked state. The command broadcast is therefore not constructed as an explicit desired-state ON/OFF request:

```text
command = byte[2] { 0x69, 0x00 }
broadcast action = com.dnake.ifationhome.ACTION_SEND_COMMAND
type = 1  (observed in the live SendCommand log)
```

CommonService receives the byte array and calls Encode.sendToCenter. `PersonalActivity.dealData` contains decoding logic for Bluetooth, speech and music values, including a Bluetooth bit in its decoded status data. The inspected code does not show that this decoded value updates `NativeSettingView.isBluetoothOpen`. The Bluetooth bit was later located empirically in the raw status frame (section 9.4); it has not been cross-checked against the `dealData` decoder.

### 9.3 Live-observed switch frame and status

The APK's outgoing `SendCommand` log exposes this frame on five switch actions in `logcat.txt` (chair clock December 23, 00:30:27.290, 00:30:35.810, 00:30:52.790, 00:31:01.270 and 00:31:09.930):

The chair clock runs on `Asia/Shanghai` (UTC+8), so its log dates are a day ahead of this document's December 22 session.

```text
Observed on each logged switch action:
7E 01 10 80 80 14 FF 05 07 02 69 00 9B 7E
```

Each action is preceded by a `/ui/touch/event` log and followed about 200 ms later by `onPropertyChanged bluetooth`. The owner reports toggling Bluetooth off and on and connecting the phone each time; the same `69 00` frame appeared on both directions. The owner also observed immediate phone disconnection after switching Bluetooth off. These observations establish the outgoing frame and its association with the UI action. `logcat.txt` contains no `dnake_control` serial frames; the state telemetry was found in later captures (section 9.4).

The earlier proposed ON frame ending in `69 01 9C` was inferred from treating the second byte as a desired-state value. That interpretation is contradicted by the APK callback and the live log: `69 01` has not been observed, and the switch callback always passes `0`. Do not use the proposed `69 01` frame as a validated ON command.

Frame layout inferred from the encoder and confirmed as logged output:
- Leading/trailing `7E` delimiters.
- Fixed address/type/header fields `01 10 80 80 14 FF` for this encoder path.
- Length value `05`.
- Command group/subtype `07 02`.
- Command ID `69`.
- Fixed observed argument `00`.
- Additive eight-bit checksum `9B`.

Because the same frame accompanies both UI directions, it appears to be a toggle/event request or another action whose meaning depends on controller state. This is an inference from user-observed behavior, not a decoded hardware acknowledgement. Encode.makeCommand also implements escaping involving `7E`, `5E`, `7D`, and `5D`; the complete escaping/length behavior for all possible frames has not been validated.

The same frame appears in the `dnake_control` serial log (`--> 7E 01 10 80 80 14 FF 05 07 02 69 00 9B 7E`), where it takes the place of the routine poll `07 02 00 00`. It has not been captured electrically. Repeating it is not an idempotent ON or OFF request. Check the status bit first. Do not send guessed frames or use the shared control daemon to actuate motors.

### 9.4 Status frame telemetry

`dnake_control` logs serial traffic under tag `I/dnake_control`: `-->` to the main board and `<--` from it. The status frame arrives about every 100 ms, including while the chair is powered off.

Decoding:
- Undo escaping first: `5E 7D` means `7E`. The decoder also maps `5E 5D` to `5E`, which is assumed and was not specifically verified.
- A status frame has `2D` at byte 7 and is 54 bytes after unescaping. Byte 0 is the leading `7E`.
- The second-to-last byte is the eight-bit sum of byte 1 through the byte before it. All 2,952 status frames in `logcat-ops-20261222.txt` passed this checksum check.

| Field | Location | Observed values |
|---|---|---|
| Power | byte 10 | `41` on; `40` just powered off; `00` idle, 7 to 10 seconds later |
| Bluetooth | byte 38, mask `0x20` | set = on; clear = off |

The Bluetooth bit changed within half a second of each switch command observed (chair clock 00:43:29, 00:44:38, 00:47:13 and 00:50:20). It stayed set through a power-off. Connecting and disconnecting the phone produced no change in the frame, so no phone-connection indicator has been found. Other bytes change during operation and after power-off and are not decoded.

`decode_status.py` takes log files as arguments and prints power and Bluetooth transitions and checksum mismatches.

Program and timer fields, found by switching programs on the chair:

| Field | Location | Meaning |
|---|---|---|
| Program | byte 12 | `0` none; otherwise the app's program number |
| Minutes left | byte 40 | resets to 15 on each program change in testing |
| Seconds left | byte 41 | counts down once a second; frozen while paused |

Program numbers, from `DataUtils.getProgramName` and `MainActivity.setModelImg` in the app: 1 Demo, 2 Smart Care, 3 Neck and Shoulder, 4 Thai Stretch, 5 Body Circulation, 6 Care, 7 Deep Tissue, 8 Gentle, 9 Relax, 10 Lumbar Care, 11 Recover, 12 Calm, 13 Energetic Morning, 14 Revitalize, 15 Fatigue, 16 Sweet Dreams, 17 Metal, 18 Wood, 19 Water, 20 Fire, 21 Earth, 100 Pain Massage, 101 Custom Massage, 102 Manual Massage. Numbers 3, 16 and 101 were matched against the status frame; Smart Care was also seen in reports.

The selected profile is not in the status frame. It is the `nickName` field of the `user` entry in `/data/data/com.dnake.ifationhome/shared_prefs/5623A_pad_7.xml`. That entry also holds account and body details, which should not be read out.

### 9.5 Remote Bluetooth-off with the chair powered off

Test on December 22 (chair clock December 23):

1. The owner turned Bluetooth on, connected the phone and powered the chair off (00:47:23). The chair reached idle by 00:47:33 with the bit still set, and the phone stayed connected.
2. Over ADB, the screen was woken with `input keyevent 26`. This key toggles the screen, so check `dumpsys power` first.
3. A tap on the home page's user name did nothing. `am start -n com.dnake.ifationhome/.ui.personal.PersonalActivity` opened the personal pages.
4. `input tap 144 382` selected **Setting**. `uiautomator dump` showed `sb_bluetooth` checked.
5. `input tap 936 242` flipped the switch (00:50:20). The app sent the `69 00` frame, the status bit cleared and the owner reported that the phone disconnected.
6. `input keyevent 26` put the screen back to sleep.

Tap coordinates apply to this UI version. This was tested once. Bluetooth was left off, so it must be turned on again before the next use of chair audio.

### 9.6 Direct toggle over UDP (preferred)

Sending the logged frame to `dnake_control` from the chair's shell toggles Bluetooth without waking the screen or using the app:

```sh
timeout 15 adb -s "$D" shell 'echo -n -e "\x7e\x01\x10\x80\x80\x14\xff\x05\x07\x02\x69\x00\x9b\x7e" | /system/xbin/nc -u -w 1 127.0.0.1 10060'
```

Tested twice with the chair powered off and the screen off: the status bit went off, on, off, and each frame appeared in the `dnake_control` serial log. The host command ended by `timeout` (exit 124) although the frame was sent; no `nc` process was left on the chair. Confirm the result from the status bit, not the exit code. This is still a toggle, so check the bit first. The app's on-screen switch is not told about a direct send and may show the wrong state. The phone's reaction was not separately confirmed for this method.

## 10. Detecting actual chair state

### 10.1 Android power manager observation

A standby sample of dumpsys power revealed:

| Field | Observed value |
|---|---|
| mWakefulness | Asleep |
| mIsPowered | true |
| mPlugType | 1 |
| mScreenOn | false |
| mActualBacklight | 0 |
| mScreenOffTimeoutSetting | 600000000 ms (~6.94 days) |
| mLastSleepTime | 4,301,549 ms prior (~71m 42s) |
| mLastWakeTime | 6,217,618 ms prior (~103m 38s) |
| mWakeLockSummary | 0 |
| Wake Locks | SCREEN_BRIGHT_WAKE_LOCK 'WakeTask', PID 849 |

The very long timeout suggests explicit application handling rather than an ordinary short Android display timeout. Static analysis confirms the distinction: MainActivity.dealPower handles actual chair power and independent tablet-screen actions.

### 10.2 Application-specific state messages

The actual APK includes the following strings, logged with tag `yxa` and/or associated paths:

| Log text | Meaning |
|---|---|
| 椅子开机，执行亮屏 | Chair powers on; execute screen wake |
| 椅子关机，执行息屏 | Chair powers off; execute screen sleep |
| 按压平板电源键，执行息屏 | Tablet power key; execute screen sleep |
| 按压平板电源键，执行亮屏 | Tablet power key; execute screen wake |
| power: | Power transition debug text |
| closeScreen: | Screen sleep diagnostic |

The method tracks a power Boolean, pause Boolean and massagePowerStatic. When the chair powers on it may wake the display and retrieve chair information; when it powers off it closes relevant UI views and calls closeScreen. The latter checks contextual conditions (alarms, diagnostics, body checks, OTA activity). As a result, screen state alone is not authoritative.

Live logcat confirms the chair-specific transitions. `logcat-ops-20261222.txt` shows `power:true-->false` with `椅子关机，执行息屏` and `closeScreen` at chair clock 00:42:45 and 00:44:52, and `power:false-->true` with `椅子开机，执行亮屏` at 00:43:07. A type 5 screen/controller frame (`... 08 04 00 F8 2D ...`) accompanied them. These messages are not in the earlier `logcat.txt`. This does not prove every shutdown path is logged.

The preferred state source is the status frame (section 9.4), which reports current state rather than only transitions, so a monitor can recover after a restart. Android wakefulness is not a substitute.

## 11. Practical verification plan

### Phase A — Reproduce the confirmed UI behavior

Run from WSL2:

```sh
D=192.168.1.50:5555
adb -s "$D" logcat -v time |
    grep --line-buffered -E 'SendCommand|椅子开机|椅子关机|power:|closeScreen'
```

Completed: switch actions, power transitions, state feedback and one remote Bluetooth-off with the chair powered off (sections 9.4, 9.5 and 10.2). To watch state changes:

```sh
adb -s "$D" logcat -v time > capture.txt      # Ctrl-C when done
python3 decode_status.py capture.txt
```

### Phase B — Passive localhost capture

Check for a capture utility without modifying the device:

```sh
adb -s "$D" shell 'ls -l /system/bin/tcpdump /system/xbin/tcpdump'
adb -s "$D" shell 'busybox --list | grep tcpdump'
```

If available, passively capture only the known internal messaging ports while operating the Bluetooth switch from the UI:

```sh
adb -s "$D" shell "tcpdump -i lo -nn -tttt -s 0 -X 'udp and (port 10060 or port 10061 or port 9804 or port 9801)'"
```

This has not been run and is no longer needed for Bluetooth state, which the serial log provides. A router capture cannot observe the chair's internal loopback datagrams. Avoid direct reads from ttyS2, attaching a debugger to watchdog-supervised hardware-control processes, or modifying GPIO. Capture or upload only necessary data, since logs may contain account or personal information.

### Phase C — Validate state recovery

Partly covered: Bluetooth stayed on after one controller power-off. Still to check:
- Controller power transitions versus tablet-only sleep.
- Program pause versus shutdown.
- Program completion and return to upright.
- Behavior after HA/ADB restarts or interruptions.
- Bluetooth radio state after chair shutdown and subsequent startup.
- Whether manual UI toggles can be reconciled with an external state tracker.
- Behavior across chair firmware upgrades and mains power cycles.

Where needed, collect read-only power samples:

```sh
while true; do
    printf '%s ' "$(date '+%H:%M:%S')"
    timeout 5s adb -s "$D" shell dumpsys power |
        tr -d '\r' | grep -E 'mWakefulness=|mScreenOn=|mIsPowered=' |
        sed 's/^[[:space:]]*//' | paste -sd ' ' -
    sleep 2
done
```

### Phase D — Secondary discovery

- Inspect `ls -lR /var/httpd` to determine whether a local read-only status API exists.
- Inspect `ls -l /proc/504/fd` and `/proc/504/maps` for monitor_smart resources (use current PID, not stale PID).
- Further static inspection of APK and native code to decode status frames and logs.
- Avoid executing dmsg or calling root CGI until command semantics are understood; the embedded web server and messaging framework contain many generic system operations.

## 12. Home Assistant integration design

### 12.0 Installed solution: `btauto.sh` on the chair

The script polls the newest status frame about once a second and sends the direct UDP toggle (section 9.6) when the Bluetooth bit does not match chair power. It requires two matching polls, acts once per power change, retries up to three times, and leaves later manual switch changes alone.

| Power byte | Meaning | Action |
|---|---|---|
| `41` | On | Bluetooth on |
| `43` | Paused (inferred from a pause test) | None |
| `40` | Shutting down | Bluetooth off |
| `00` | Idle | Bluetooth off |

Test results:
- The first version waited for `00` and turned Bluetooth off 11 to 13 seconds after power-off. Audio cut out for a few seconds during shutdown and then resumed until the script acted. The status bit stayed on during the cut-out, so the chair causes it; why is unknown.
- Acting at `40` turned Bluetooth off 1.6 seconds after power-off. The owner reported that the phone disconnected immediately and audio stayed off.
- Pausing did not change the Bluetooth state.
- After installation, a reboot showed the script running again with `chair off, bt=0 ok`. The subsequent full chair power off/on cycle passed; Bluetooth followed chair power as intended.
- The installer `remove` mode has not been tested. Manual removal is documented below.

Files:
- `/dnake/bin/btauto.sh` on the chair (copy: `btauto.sh` here).
- `/dnake/bin/special_init.sh` has one added line: `/system/bin/sh /dnake/bin/btauto.sh </dev/null >/dev/null 2>&1 &`
- Original boot script: `/dnake/bin/special_init.sh.orig` on the chair and `special_init.sh.orig` here.

`/dnake/bin` is mounted read-only. Check it with `adb shell logcat -d -s btauto`. To remove the script:

```sh
D=192.168.1.50:5555
adb -s "$D" shell 'mount -o remount,rw /dnake/bin &&
    cat /dnake/bin/special_init.sh.orig > /dnake/bin/special_init.sh &&
    rm /dnake/bin/btauto.sh; sync; mount -o remount,ro /dnake/bin'
adb -s "$D" reboot
```

A firmware update may overwrite `special_init.sh`, which would stop the script from starting. The app's Bluetooth switch is not told about direct toggles and may show the wrong state. The script depends on the serial log format of this firmware version (`1.0.4_20250207_Release`).

### 12.0.1 Installed: `btstatus.sh` status reporting

A separate script posts JSON to a Home Assistant webhook when state, Bluetooth, program or profile changes, and every 60 seconds:

```json
{"state":"on","bluetooth":true,"program":"Sweet Dreams","remaining":870,"user":"Name"}
```

It polls every 2 seconds, gives up on a send after 5 seconds and queues nothing. It is read-only toward the chair and runs apart from `btauto.sh`. The address is in `/dnake/bin/btstatus.url`; `install.sh report` installs it and adds its boot line. `ha-massage-chair.example.yaml` defines the sensors.

Observed in Home Assistant: on, paused, shutting down and off; Bluetooth; program changes; time remaining; and a profile switch. Guest mode has not been tried. Both scripts started by themselves after a chair reboot. Example automations are in `ha-massage-chair-automations.example.yaml`. With an unreachable address the script logged failures and carried on.

Both scripts act only on a status frame with a valid checksum whose log time has advanced since the previous poll, so frames left in the buffer after serial logging stops are ignored. `install.sh` sets the scripts to `0700` and the webhook address file to `0600`.

### 12.1 Candidate architecture: chair-side radio control

```mermaid
flowchart TD
    HW[Main massage controller] -->|Status frame| Log[dnake_control logcat]
    Log -->|adb logcat| Monitor[Local monitor]
    Monitor --> HA[Home Assistant]
    Monitor -->|adb shell nc to UDP 10060| Native[dnake_control]
    Native -->|69 00 toggle| HW
    HW --> Audio[ATS2853 Bluetooth audio]
    Audio <-->|Bluetooth| Phone[Phone]
```

This is a design, not an installed integration. Both the read path and the control path have been exercised by hand over ADB TCP port 5555. The control path is the direct UDP send in section 9.6; the screen method in section 9.5 is a fallback.

Automation policy:
- Toggle OFF only when a fresh status frame shows power `00` and the Bluetooth bit set, after a short delay.
- Recheck the bit immediately before tapping and confirm it cleared afterwards. Use bounded retries.
- If falling back to taps, verify the expected controls with `uiautomator dump` before each one. Stop if they differ.
- Stop if the chair powers on during the sequence.
- Optionally turn Bluetooth on at chair power-on, only if the bit is clear. Not tested.
- Tablet display off while chair operational -> no change.
- Unreachable or stale state -> no command; report unavailable.
- The frame does not show which phone is connected. Preserve manual override during a session and avoid interrupting another listener's audio.
- Restrict network access to the trusted monitor, do not expose a general-purpose root shell or arbitrary command interface.

Potential HA entities, after protocol validation:

| Proposed entity | Notes |
|---|---|
| binary_sensor.osaki_chair_active | Status frame byte 10 |
| binary_sensor.osaki_screen_on | Separate diagnostic |
| switch.osaki_bluetooth_audio | State from status bit; toggle only when the requested state differs |
| binary_sensor.osaki_available | Connectivity/telemetry freshness |
| sensor.osaki_firmware_version | Distinguish native and application versions |
| sensor.osaki_massage_program | Potential future decoder |
| sensor.osaki_remaining_time | Potential future decoder |
| sensor.osaki_chair_position | Potential future decoder |
| sensor.osaki_fault_code | Potential future decoder |

The massage program, remaining time, chair position and fault code entities are conceptual, not verified protocol decoder capabilities. Read-only telemetry should precede any additional remote controls; no remote movement controls are proposed here.

### 12.2 Fallback: HA plus Tasker

If direct radio control is not reliable, HA can instruct Tasker on an Android phone to disconnect only 4D Orion.

Tasker task: Osaki Disconnect -> Bluetooth Connection -> Disconnect -> select paired chair (prefer MAC once confirmed). Test manually, including Android version compatibility and reconnection behavior. No task execution has yet been reported.

Tasker profile: Event -> System -> Intent Received -> action `com.homeassistant.osaki.DISCONNECT` -> Osaki Disconnect.

Test from Home Assistant Developer Tools -> Actions (substitute actual notify action):

```yaml
action: notify.mobile_app_your_phone
data:
  message: command_broadcast_intent
  data:
    intent_package_name: net.dinglisch.android.taskerm
    intent_action: com.homeassistant.osaki.DISCONNECT
    priority: high
    ttl: 0
```

With the chair state available from the status frame, use a confirmed transition from active to standby to trigger this action; handle missed events, phone reconnection while chair is idle, and restart recovery. The example action has not been tested in a Home Assistant environment.

### 12.3 Hardware fallback

A properly rated HA-compatible power monitoring device could infer active versus standby via measured electrical consumption, if a network implementation fails. Account for pump/motor pauses, heating, charging, Bluetooth playback, and return to upright. Do not cut mains power automatically: the manual warns against abrupt power interruption while the chair is moving or massaging.

## 13. Security and operational constraints

Observed configuration is unusually permissive:
- Unauthenticated TCP ADB, already serving root shells.
- Custom telnet daemon on 9900; actual authentication not tested.
- Android engineering firmware and obsolete base OS.
- Startup script explicitly sets SELinux permissive and remounts root writable.
- Broad 0777 permissions for runtime directories, configuration and GPIO/I2C devices.
- Root-run HTTP server with CGI enabled.
- Network-visible upgrade and other legacy native endpoints.
- The controller interacts with a physical machine and a hardware watchdog.

Recommendations:
- Keep the chair isolated from WAN-initiated connections, guest and untrusted peer devices. Check both IPv4 and IPv6 exposure. A dedicated IoT subnet is only useful if firewall rules actually enforce isolation; same-subnet clients may still communicate freely.
- Limit management access to trusted diagnostic/HA hosts.
- Consider restricting outbound Internet access after verifying the effect on normal local operation and deliberate firmware updates.
- Preserve the firmware as-is during discovery and keep analysis offline. Do not exploit the upgrade, telnet, or CGI service.
- Never write arbitrary UART packets/GPIO values, stop the watchdog, or suspend hardware-control daemons.
- Do not bypass anti-clamp or other safety logic.
- Keep any on-chair addition small and reversible. `btauto.sh` and `btstatus.sh` (sections 12.0 and 12.0.1) are the persistent changes; it does not touch security mechanisms or motor control.

## 14. Outstanding questions

| Question | Status |
|---|---|
| Is the native Bluetooth switch visible on this particular UI revision? | Confirmed by user |
| Does that switch disconnect the phone immediately? | User observed disconnect on OFF and reconnect on ON |
| What exactly does command `0x69 00` mean in the controller? | Behaves as a Bluetooth toggle |
| Is there a `0x69 01` ON frame? | Not observed; previous inferred candidate is unsupported by the UI callback |
| Does the chair report Bluetooth state? | Yes: status byte 38, mask `0x20` (section 9.4) |
| Does the reported state match actual audio readiness? | Bit off coincided with phone disconnect; bit does not indicate phone connection |
| Actual paired 4D Orion MAC and comparison against Android radio MAC | Pending |
| Are chair-specific power transition log lines emitted in production? | Yes (section 10.2) |
| Is there read-only chair state telemetry? | Yes, in the `dnake_control` logcat output |
| Does the controller continue polling in standby? | Yes, status frames continue while powered off |
| Is localhost UDP access from the HA monitor needed? | Yes, from the chair's shell over ADB, using `/system/xbin/nc` (section 9.6) |
| Exact UART electrical protocol, baud and central controller identity | Unverified; unnecessary for initial Bluetooth fix |
| Is tcpdump present? | Not checked; no longer needed |
| HTTP directory contents and safe status endpoints | Pending |
| Tasker disconnect behavior on a given phone/version | Pending |
| Does the chair require cloud connectivity for normal use? | Pending |
| Does complete mains removal eliminate ping replies? | Pending |
| Does the Bluetooth setting survive a chair power-on or mains cycle? | After the reboot the bit read off; mains cycle not tested |
| Does the remote sequence work repeatedly and after long idle periods? | Pending |
| Exact controller hardware model | OG_6.95 customization confirmed; board model still unverified |

## 15. Sources and reproducibility

Primary evidence: router DHCP listing, Nmap 7.95 output (2026-12-22), ADB properties and shell diagnostics, /proc and network listings, initialization scripts, uploaded software binaries (hashes in section 7), and the live captures `logcat.txt`, `logcat-ops-20261222.txt` (switch, phone connection and power operations), `logcat-poweroff-20261222.txt` (power-off with phone connected) and `logcat-remote-off-20261222.txt` (remote Bluetooth-off). Static analysis used extracted DEX files, decoded method calls/field references and instruction words, and native executable string/ELF metadata inspection.

External references consulted earlier in the investigation:
- [Osaki Orion Duo product page](https://osakispa.com/products/4d-orion-duo-mech)
- [Orion Duo manual and warranty (PDF)](https://www.easymassagechair.com/media/wysiwyg/Brochure/Edited_Manual_instruciton_for_Orion_Duo-_Update_20250730.pdf) — Bluetooth name, electrical specifications, FCC ID, power precautions.
- [Osaki Home application](https://play.google.com/store/apps/details?id=com.osaki.osakihome) — official mobile remote-control app.
- [FCC ID: YMX-ATS2853](https://fccid.io/YMX-ATS2853) — module filing.
- [ATS2853 product brief](https://offer-product.oss-cn-beijing.aliyuncs.com/product/offer/attachment/2890602712/file/subPdf_121869_56320_20211018-204914240.pdf) — standalone Bluetooth audio capabilities.
- [DNAKE massage chair panel KP05 documentation](https://manuals.plus/dnake/kp05-massage-chair-control-panel-manual) — corroborates DNAKE manufacture of custom massage-chair panels and UART architecture; KP05 is **not** asserted to be the controller installed here.
- [MAC OUI 78:BE:81](https://maclookup.app/macaddress/78be81) — FN-LINK registration.
- [Android Debug Bridge documentation](https://developer.android.com/tools/adb)
- [Historical Bluetooth manager AIDL](https://android.googlesource.com/platform/frameworks/base/+/b661bb7/core/java/android/bluetooth/IBluetoothManager.aidl)
- [Tasker Bluetooth Connection action](https://tasker.joaoapps.com/userguide/en/help/ah_bluetooth_connection.html)
- [Home Assistant Companion notification commands](https://companion.home-assistant.io/docs/notifications/notification-commands/)

**Bottom line:** `btauto.sh` on the chair turns Bluetooth on and off with chair power, which solves the original problem in testing. Still worth checking: a power cycle after the reboot, a mains power cycle, and behavior after any firmware update.
