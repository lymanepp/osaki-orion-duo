# From a Bluetooth Annoyance to a Local Massage Chair Integration

**A chronological technical account of the Osaki Orion Duo 4D investigation**  
**December 22, 2026**

*Names and device identifiers have been replaced with placeholders. Substitute your own chair's IP address; MAC addresses keep only the manufacturer prefix.*

## 1. The original problem

The owner's initial prompt:

> My fancy Osaki Orion Duo 4D chair (that's a mouthful) has bluetooth that stays connected to my phone even after the chair is turned off. That's very annoying. I use Tasker on my phone, Home Assistant (duh) and the chair *is* connected to the interwebs. Help me solve this dilemma.

The objective was to prevent the phone's audio from continuing to route to the chair after a massage, preferably without requiring the owner to disconnect manually or disable Bluetooth on the phone.

The investigation proceeded collaboratively: ChatGPT researched the device, proposed specific diagnostic commands, interpreted their results, and analyzed extracted software. The owner executed the commands on his own router and WSL2 workstation, operated the chair, and supplied the resulting output and binary files. ChatGPT did not remotely administer the chair.

## 2. Establishing the initial solution paths

The first step was researching the product's documentation and the capabilities of the software already available to the owner.

The Orion Duo manual identifies its Bluetooth device as **4D Orion**. It also distinguishes turning off the controller from switching off mains power. The Osaki Home companion application supports remote control, establishing that the product has some form of network-connected control architecture.

Research confirmed two additional capabilities:

- Tasker supports disconnecting a specific paired Bluetooth device.
- The Home Assistant Android Companion App can deliver a broadcast intent to Tasker.

That provided a workable initial architecture:

```text
Chair enters standby
        |
Home Assistant detects state change
        |
HA Companion App broadcasts an Android intent
        |
Tasker disconnects 4D Orion
```

The missing element was reliable detection of the chair's operational state. A power-monitoring smart plug was one possibility, but the existing network connection warranted investigation first. A documented local API or existing HA integration for this particular model was not found in the initial search.

## 3. Identifying the chair on the network

The owner supplied the DHCP lease table from his OpenWrt router:

```sh
cat /tmp/dhcp.leases
```

Most devices on the suspected IoT subnet were recognizable by hostname. One unidentified Android device stood out:

```text
78:be:81:00:00:00 192.168.1.50 android-0123456789abcdef
```

A MAC address lookup identified the prefix `78:BE:81` as belonging to FN-LINK Technology, a wireless-module manufacturer. Combined with the generic Android hostname and the chair's touchscreen controller, this made `192.168.1.50` the strongest candidate.

The owner tested reachability:

```sh
ping 192.168.1.50
```

The device continued responding after the chair was turned off. Network availability alone therefore could not distinguish operational power from standby.

The next diagnostic step was to identify the device's exposed services.

## 4. Discovering an embedded Android controller

The owner ran a complete TCP service scan from the router:

```sh
nmap -Pn -sV -p- -T3 192.168.1.50
```

The scan returned four open ports:

| Port | Service |
|---|---|
| 80/TCP | mini_httpd 1.19 |
| 5555/TCP | Android Debug Bridge |
| 9800/TCP | Unidentified binary protocol |
| 9900/TCP | BusyBox telnetd |

Nmap also reported the Android device name and model as `v902`.

Port 5555 was the most useful discovery. Instead of having to infer the chair's behavior from encrypted cloud traffic or reverse-engineer the mobile application's Internet API, it might be possible to inspect the embedded system directly using standard Android diagnostic tools.

## 5. Establishing read-only diagnostic access

From WSL2, the owner connected:

```sh
adb connect 192.168.1.50:5555
adb devices
```

The device accepted the connection:

```text
192.168.1.50:5555 device
```

Three diagnostic commands followed:

```sh
D=192.168.1.50:5555
adb -s "$D" shell id
adb -s "$D" shell getprop
adb -s "$D" shell pm list packages -f
```

The shell identity was:

```text
uid=0(root) gid=0(root) context=u:r:adbd:s0
```

The properties and installed applications established the following:

| Component | Finding |
|---|---|
| Hardware | Allwinner A33, ARMv7 |
| OS | Android 4.4.2, SDK 19 |
| Android base build | July 2015, engineering build |
| Product model | v902 |
| Custom model | OG_6.95 |
| Main application | com.dnake.ifationhome |
| Main APK | /system/app/SuperPad.apk |
| Debugging | TCP ADB with root privileges and no interactive authorization |

Research corroborated that DNAKE manufactures Android-based massage-chair control panels, including custom panels for Ogawa. This evidence linked the otherwise generic software platform to the product. The exact installed panel model was not established by the published DNAKE documentation.

The application's subsequent binary analysis would confirm the device's identity more decisively through its chair-specific functionality.

## 6. Finding a usable power-state signal

The next step was inspecting Android's power manager while the chair was off:

```sh
adb -s "$D" shell dumpsys power
```

The output included:

```text
mWakefulness=Asleep
mIsPowered=true
mScreenOn=false
mActualBacklight=0
mScreenOffTimeoutSetting=600000000
```

This was useful for two reasons:

1. The Android controller remained electrically powered while logically asleep, explaining why the device continued answering pings.
2. Its screen timeout was nearly seven days, suggesting that ordinary Android inactivity was unlikely to be the main reason it entered sleep.

It appeared possible to monitor the controller's wakefulness from Home Assistant. However, wakefulness would need to be distinguished from the actual chair's operational state before being used as an authoritative automation trigger.

The investigation next examined whether the chair's Bluetooth could be controlled directly, removing Tasker from the design altogether.

## 7. Distinguishing the two Bluetooth subsystems

The Orion Duo manual identifies FCC ID **YMX-ATS2853**. Research into the module established that the ATS2853 is a self-contained Bluetooth audio processor capable of receiving and decoding A2DP audio independently of Android.

The embedded controller reported its own Bluetooth address as:

```text
22:22:98:00:00:00
```

The owner queried the Android Bluetooth stack:

```sh
adb -s "$D" shell dumpsys bluetooth_manager
adb -s "$D" shell settings get global bluetooth_on
adb -s "$D" shell service list | grep -i bluetooth
```

The power setting returned `0`; the Bluetooth manager service existed, but its diagnostic dump contained no output.

This made a separate audio radio the leading explanation. The Android OS's Bluetooth setting was not an appropriate substitute for controlling the chair's audio subsystem. Confirming the phone was connected simultaneously, or comparing its paired-device MAC, remained useful validation.

The relevant question became: **How does the chair's software communicate with its Bluetooth audio hardware?**

## 8. Examining the native Linux software

The owner inspected the system using its available BusyBox commands and process listings. The controller was found to have approximately 416 MiB of Linux-visible RAM, 8 GB class flash storage, and a Linux 3.4.39 kernel built in October 2021.

More significant than the hardware specifications was the native process inventory:

```text
/var/bin/dnake_control
/var/bin/dnake_media
/var/bin/dnake_talk
/var/bin/monitor
/var/bin/monitor_smart
/var/bin/upgrade
com.dnake.ifationhome
com.dnake.ifationhome:socket
```

The Android application was part of a larger embedded system. Native services, rather than Android's standard hardware APIs alone, appeared responsible for communication with the external controller.

The owner identified resources opened by the relevant processes:

```sh
ls -l /proc/543/fd
ls -l /proc/572/fd
busybox netstat -lntup
```

Process IDs shown here were valid at that specific observation and would need to be rediscovered after a restart.

The `dnake_control` process had open descriptors for:

- `/dev/ttyS2` — a bidirectional serial device.
- `/dev/gpio` — board-level hardware access.
- `/dev/watchdog` — a hardware watchdog.
- Several local UDP sockets.

The UDP listeners revealed a particularly interesting pair:

| Port | Process |
|---|---|
| 10060/UDP, localhost | dnake_control |
| 10061/UDP, localhost | com.dnake.ifationhome |
| 9804/UDP, localhost | dnake_control |
| 9801/UDP, localhost | com.dnake.ifationhome |

The process inventory also established that TCP 9800 belonged to the firmware upgrade daemon, rather than a verified operational API.

These observations suggested a software architecture in which the Android application exchanged messages with the native controller, which in turn communicated with the chair hardware over serial.

There was no need to interfere with live serial communications or physical hardware to investigate that interface.

## 9. Mapping the manufacturer's firmware architecture

Directory listings revealed dedicated manufacturer partitions:

```text
/dnake/bin
/dnake/cfg
/dnake/data
```

The persistent executable directory contained the native binaries, configuration XML files, startup scripts, and messaging utility. Several files had recent modification dates corresponding to an OTA update the owner recalled receiving shortly after connecting the chair to the Internet.

The small configuration files and startup scripts were inspected directly.

Two pieces of evidence established the Ogawa customization:

```xml
<sys>
    <og>1</og>
</sys>
```

```sh
setprop ro.model OG_6.95
```

The firmware identified itself as:

```text
1.0.4_20250207_Release
```

The application supervisor configuration explicitly referenced:

```text
com.dnake.ifationhome/com.dnake.ifationhome.service.CommonService
/ui/run
```

The initialization scripts showed how native executables were copied into runtime directories and supervised. They also showed that the remote debugging interface and permissive security configuration were deliberate features of this firmware.

These findings narrowed the most relevant components to:

1. The chair-specific Android application.
2. The native hardware controller.
3. The internal message transport connecting them.

## 10. Acquiring the software for offline analysis

The owner extracted four files through his ADB connection and uploaded them for analysis:

```sh
adb pull /system/app/SuperPad.apk
adb pull /dnake/bin/dnake_control
adb pull /dnake/bin/monitor_smart
adb pull /dnake/bin/dmsg
```

The three native files were identified as stripped, dynamically linked, 32-bit ARM ELF objects. The APK contained two Dalvik executable files, native libraries, and a large collection of massage-specific user-interface resources.

ChatGPT inspected the files offline using:

- File-type and executable metadata inspection.
- ZIP extraction of the APK's DEX files.
- Native executable and DEX string analysis.
- A small Python parser for DEX class definitions, method identifiers, field references, and Dalvik instructions.

The useful advantage of the custom DEX parser was that it could identify not merely that certain strings existed, but **which application methods referenced them, and which methods were called in succession**.

For example, a representative first-pass search was:

```sh
strings -a dnake_control |
    grep -Ei 'bluetooth|massage|uart|ttyS|power|standby'
```

The analysis then focused on application classes containing Bluetooth, command encoding, message transport, and chair state handling.

The binaries were not executed. A complete decompilation of every native function or Android method was unnecessary for discovering the relevant pathways.

## 11. Locating the chair's own Bluetooth switch

Analysis of the APK uncovered this class:

```text
com.dnake.ifationhome.ui.personal.view.NativeSettingView
```

References in its methods exposed a Bluetooth UI switch, its associated Boolean state, and the switch-change callback.

Tracing that callback established that toggling the switch leads to:

- Command identifier decimal **105**, or **0x69**.
- A Boolean parameter representing the requested state.
- An Android broadcast delivered to the application's own control service.

The application creates a two-byte command, conceptually:

```text
[0x69, requested Bluetooth state]
```

and sends it using:

```text
com.dnake.ifationhome.ACTION_SEND_COMMAND
```

The broadcast contains an integer `type` and a Java byte-array `command`. The receiver is registered in `CommonService`.

This finding was pivotal: it established a code-level pathway to the chair's separate hardware Bluetooth subsystem, rather than just the Android OS's radio.

## 12. Tracing the command to the hardware controller

The command was followed through the application's service and encoder:

```mermaid
flowchart TD
    A["NativeSettingView Bluetooth switch"] --> B["setEvent: 0x69 + requested state"]
    B --> C["ACTION_SEND_COMMAND broadcast"]
    C --> D["CommonService"]
    D --> E["Encode.sendToCenter"]
    E --> F["Encode.makeCommand"]
    F --> G["DmsgReceive.to"]
    G --> H["127.0.0.1:10060 / dnake_control"]
    H --> I["External hardware controller"]
    I -.-> J["Bluetooth audio module"]
```

The Java bytecode explicitly defined the complementary endpoints:

| Internal endpoint | Address |
|---|---|
| /dnake_control | 127.0.0.1:10060/UDP |
| /og_receive | 127.0.0.1:10061/UDP |

This matched the earlier live socket inventory exactly.

The encoder and send instructions indicated that a raw binary command frame was passed to the UDP datagram path. The generic DNAKE `dmsg` utility separately contained a text-based message protocol using `MSG/1.0`; the two should not be conflated.

The route from the Android switch to the encoded local datagram was identified by static analysis. The downstream interaction between the native process, main controller, and audio module remains an architectural inference until validated against actual device behavior.

## 13. Reconstructing the Bluetooth command frames

Inspection of the frame construction and checksum methods yielded these two candidate packets:

```text
Bluetooth OFF
7E 01 10 80 80 14 FF 05 07 02 69 00 9B 7E

Bluetooth ON
7E 01 10 80 80 14 FF 05 07 02 69 01 9C 7E
```

Their structure consists of delimiters, fixed header fields, a length field, command-group fields, the Bluetooth command identifier, the Boolean parameter, and an additive checksum.

The only differences between these candidate packets are the requested Boolean state and its corresponding checksum.

The receiver-side code in `PersonalActivity.dealData` also decodes a Bluetooth status flag from the decoded hardware status array. This creates a potential route to state confirmation instead of blindly assuming a transmitted command succeeded.

The frames were reconstructed from Dalvik instructions and their checksums were verified arithmetically. They were **not** transmitted to the chair, and no live capture has yet established byte-for-byte equivalence with its actual outgoing messages.

## 14. Finding true chair power-state detection

Further examination of the APK located the method:

```text
com.dnake.ifationhome.ui.home.MainActivity.dealPower
```

The method handles actual chair power transitions independently of the tablet's own power-button behavior. Its diagnostic log messages make that distinction explicit:

| Log text | English meaning |
|---|---|
| 椅子开机，执行亮屏 | Chair powers on; wake the screen |
| 椅子关机，执行息屏 | Chair powers off; sleep the screen |
| 按压平板电源键，执行息屏 | Tablet power key pressed; sleep the screen |
| 按压平板电源键，执行亮屏 | Tablet power key pressed; wake the screen |

This discovery supplied a better prospective trigger than mere Android wakefulness. Home Assistant could potentially distinguish the actual chair powering off from the display being turned off while it is still operating.

The application also contains a debug log call tagged `SendCommand`, which formats outgoing packet bytes as hexadecimal. Together, the two sets of log messages suggested an efficient way to validate both the operational power detection and the Bluetooth frame reconstruction.

The proposed next diagnostic command was:

```sh
adb -s "$D" logcat -v time |
    grep --line-buffered -E 'SendCommand|椅子开机|椅子关机|power:|closeScreen'
```

The next live test would use the actual chair UI to toggle Bluetooth, check whether the phone disconnects, and observe the logs when the chair powers on and off. Production logging may suppress debug messages; passive capture of the localhost UDP traffic is the alternative if an appropriate packet-capture utility is available.

## 15. The resulting solution design

The investigation began with the prospect of using Tasker to disconnect one Android phone from an idle Bluetooth speaker.

It ended with a much more direct, locally controlled architecture:

```mermaid
flowchart TD
    A["Actual chair power state"] --> B["Local monitoring"]
    B --> C["Home Assistant"]
    C --> D{"Chair active?"}
    D -->|Yes| E["Enable chair Bluetooth if configured"]
    D -->|No| F["Disable chair Bluetooth after normal shutdown"]
    D -->|Unknown| G["Preserve radio state; report unavailable"]
    E --> H["Verified local audio command"]
    F --> H
    H --> I["Native chair controller"]
    I --> J["Bluetooth audio hardware"]
```

Potential advantages include:

- Correcting the issue at its source.
- Supporting every paired phone without installing Tasker on each.
- Avoiding a power-monitoring plug and mains switching.
- Operating locally without requiring access to the manufacturer's cloud for chair-state detection.
- Providing a foundation for additional read-only chair telemetry in Home Assistant.

The original HA-to-Tasker solution remains a viable fallback, subject to testing the phone's ability to disconnect the specific device.

## 16. Final findings and remaining validation

| Question | Result at the end of the investigation |
|---|---|
| Which device is the chair? | 192.168.1.50; identification supported by its chair-specific APK and Ogawa firmware |
| Can the controller be inspected locally? | Yes; owner verified root ADB access |
| Can connectivity indicate standby? | No; ping continues when the chair is off |
| Does the APK distinguish chair power from screen sleep? | Yes; confirmed in its bytecode |
| Does Android's Bluetooth setting control the chair audio? | Not established; evidence favors a separate audio module |
| Does the application have its own hardware Bluetooth switch? | Yes; confirmed in its bytecode |
| Which command does it use? | 0x69 with a Boolean state |
| Where does the chair-specific protocol send commands? | UDP localhost port 10060 |
| Where does it receive hardware data? | UDP localhost port 10061 |
| Have exact candidate ON/OFF frames been reconstructed? | Yes; static analysis and checksum verification |
| Has the actual Bluetooth hardware effect been tested? | No |
| Has a complete Home Assistant integration been installed? | No |

The remaining steps are deliberately limited:

1. Operate the manufacturer's Bluetooth switch and confirm it affects the Pixel's connection.
2. Capture or log the exact outgoing bytes and compare them with the reconstructed frames.
3. Confirm repeatable actual-chair power transitions, including normal session completion and independent screen sleep.
4. Implement and validate a narrow, audio-only local control transport, with reliable state reconciliation and bounded retries.
5. Keep the control interface restricted to trusted systems; do not expose the root shell or the legacy firmware services to untrusted networks.

The investigation used read-only diagnostics and offline analysis. The chair's firmware, startup scripts, hardware watchdog, and physical motion controls were left unchanged.

## Conclusion

The successful sequence was:

```text
Product documentation
    → DHCP and MAC identification
    → Network service discovery
    → Root ADB diagnostics
    → OS and power-state inspection
    → Bluetooth subsystem identification
    → Native process and socket mapping
    → Firmware configuration analysis
    → Software extraction
    → Offline DEX and native binary analysis
    → Hardware Bluetooth command discovery
    → Binary frame reconstruction
    → True chair power-state identification
    → Local HA integration design
```

The most important development was discovering that the manufacturer's own application already implements the functionality needed to control Bluetooth audio. Rather than inventing a workaround, the investigation found and traced the existing control pathway.

The result is a concrete, evidence-based route to solving the original annoyance. It is not yet a demonstrated operational fix: the remaining live validation must precede deployment.

## References

- [Osaki Orion Duo instruction manual](https://www.easymassagechair.com/media/wysiwyg/Brochure/Edited_Manual_instruciton_for_Orion_Duo-_Update_20250730.pdf)
- [Osaki Home companion app](https://play.google.com/store/apps/details?id=com.osaki.osakihome)
- [FN-LINK MAC address registration](https://maclookup.app/macaddress/78be81)
- [DNAKE massage chair panel documentation](https://manuals.plus/dnake/kp05-massage-chair-control-panel-manual) — corroborative evidence about the manufacturer, not identification of the exact installed panel.
- [ATS2853 FCC filing](https://fccid.io/YMX-ATS2853)
- [ATS2853 product brief](https://offer-product.oss-cn-beijing.aliyuncs.com/product/offer/attachment/2890602712/file/subPdf_121869_56320_20211018-204914240.pdf)
- [Android Debug Bridge documentation](https://developer.android.com/tools/adb)
- [Tasker Bluetooth Connection action](https://tasker.joaoapps.com/userguide/en/help/ah_bluetooth_connection.html)
- [Home Assistant Companion notification commands](https://companion.home-assistant.io/docs/notifications/notification-commands/)

Primary evidence: the owner's actual router and chair diagnostic output, supplied initialization scripts, and the four software binaries analyzed during the conversation. The separate technical reference contains the detailed inventory, file hashes, command details, and outstanding questions.

## Addendum: Transition from ChatGPT/web research to Codex workspace analysis

The walkthrough above records the earlier ChatGPT/web investigation and its conclusions as they stood at that handoff. Codex then continued in the local workspace, using the supplied APK, binaries, and `logcat.txt`. This addendum records only Codex's findings from that session and corrects the earlier Bluetooth interpretation. It stops before subsequent work.

### Corrections from local APK and logcat review

- The `NativeSettingView` switch callback stores the checked value in its local `isBluetoothOpen` field, but calls `setEvent(0x69, 0)`. It does not pass the checked value. Therefore the earlier description in sections 11–13 of separate desired-state ON/OFF arguments was not supported.
- `logcat.txt` contains five touchscreen switch actions. Each logged the same outgoing frame, `7E 01 10 80 80 14 FF 05 07 02 69 00 9B 7E`; no `69 01` frame appeared. The frame was preceded by a `/ui/touch/event` log and followed by `onPropertyChanged bluetooth`.
- The owner observed that switching Bluetooth off disconnected the phone, and switching it on allowed the phone to reconnect. Because the same frame accompanied both directions, `69 00` appeared to be a toggle or event request, rather than a state-specific command. The app's outgoing log did not establish the full UDP/electrical transmission or provide authoritative Bluetooth-state feedback.
- Live chair logs separately showed `power:false-->true` with `椅子开机，执行亮屏` and `power:true-->false` with `椅子关机，执行息屏`, distinguishing chair power transitions from tablet-only screen actions. A shutdown capture showed a type 5 screen/controller frame and no `0x69` Bluetooth frame in that interval.

At this transition, the physical switch effect and chair-power logs had been observed, but status-frame telemetry and direct remote UDP control had not yet been validated. Those later findings are outside this addendum.

## Part Two: From observation to a working system (Claude Code)

*Appended December 22, 2026, by Claude Code (Claude Sonnet 5.6), which took over in the owner's workspace after the Codex session. Nothing above has been edited. Where earlier text is wrong or has been overtaken, the corrections are listed at the end.*

The premise is worth stating. The owner describes himself as somebody who forgot how to hack hardware 40 years ago. By early afternoon the chair was fixing its own Bluetooth problem and reporting to Home Assistant, with no soldering, no case opened and no vendor file patched.

Times below are the owner's local time on December 22. The chair's clock runs on Chinese time, so its logs read December 23. The extracted APK and binaries were already on disk at 01:17.

### A. Checking the handoff (late morning)

Claude first compared the technical reference with `logcat.txt` instead of accepting it. The five `69 00` frames were there and the checksum worked out. The chair power messages were not in that file, although the reference said live logcat had shown them. Later captures did show them.

The owner then asked, in effect, whether the chair could be controlled over ADB, and when told "probably", replied that he had asked for it to be tried. A screenshot showed the Bluetooth switch on screen. Two simulated taps (`input tap`) turned it on and off again, and the app logged the same frame each time. Remote control worked, but the screen method was clumsy, and the switch position was only the app's own opinion.

### B. The breakthrough: the chair was narrating itself (about 11:45)

The owner offered to run a whole routine while the log was recorded: power off, power on, Bluetooth on, connect the phone, disconnect, connect, Bluetooth off, power off.

The capture held something nobody had looked for. `dnake_control` prints its serial traffic to logcat in both directions, including a status frame from the main board about every 100 ms. Lining up byte changes with the timed actions gave the answer that static analysis had not:

| Field | Location | Values |
|---|---|---|
| Power | byte 10 | `41` on, `43` paused (found later), `40` shutting down, `00` idle |
| Bluetooth | byte 38, mask `0x20` | on or off, as the controller sees it |

Positions are counted after undoing the escape `5E 7D` → `7E`, with the leading `7E` as byte 0. The second-to-last byte is an additive checksum; all 2,952 frames in that capture passed. Connecting and disconnecting the phone changed nothing in the frame.

No UART was tapped and no protocol analyzer was used. A debug log left switched on in production firmware did the work.

### C. Reproducing the fault, then curing it by hand (about 11:47–11:55)

With the phone connected, the owner powered the chair off. It went idle with the Bluetooth bit still set and the phone stayed connected: the original complaint, now visible as data. With the chair off, the switch was flipped remotely and the phone disconnected.

The owner then asked for a way that did not wake the screen. The chair has `/system/xbin/nc`, which sends UDP. (Claude had said there was no `nc`, having looked only at BusyBox.) Sending the app's own frame to `127.0.0.1:10060` toggled Bluetooth with the screen dark:

```sh
echo -n -e "\x7e\x01\x10\x80\x80\x14\xff\x05\x07\x02\x69\x00\x9b\x7e" |
    /system/xbin/nc -u -w 1 127.0.0.1 10060
```

This also settled the open question in section 12: `dnake_control` accepts the raw binary frame.

### D. Moving the fix onto the chair (about 11:55–12:10)

The owner's next question replaced the whole architecture: rather than have Home Assistant meddle with the chair, could the chair do it by itself?

`btauto.sh` is a short shell script that reads the newest status frame and sends the toggle only when Bluetooth does not match chair power. Because the frame reports state, a toggle command is safe to use. It acts once per power change, so a manual switch during a session is left alone.

The first version waited for `00`. It worked twice, and the owner noticed something the logs did not explain: the audio cut out as the chair shut down, came back, then died when the script acted 11 to 13 seconds after power-off. Acting at `40`, the start of shutdown, cut that to 1.6 seconds. The phone disconnected at once and stayed quiet. A pause reads `43`, so pausing does nothing.

The script went into `/dnake/bin`, started by one added line in `special_init.sh`, with the original saved. That partition is read-only, so it was made writable just long enough to copy. After a reboot the script started by itself. From the owner's first message to Claude Code at 11:39 to the installed fix, confirmed by 12:11, took about half an hour.

### E. Reporting to Home Assistant (about 12:30–13:30)

The division of labor stayed: the chair controls itself, and Home Assistant only listens. A second, independent script, `btstatus.sh`, posts JSON to a webhook on each change and once a minute. If HA is down, the chair does not care.

The snags were ordinary ones:

- HA's address was guessed from the old DHCP listing with port 8123. The address was right; HA had moved to port 80.
- The package file name had a hyphen, which HA rejects. Its log said so.
- The sensors then "did not appear" because the owner was searching for different names.

The owner kept asking what else the chair knew:

- **Program and timer:** byte 12 is the program number; bytes 40 and 41 are minutes and seconds left. The names came from a lookup method in the APK (`DataUtils.getProgramName`).
- **User:** the selected profile's nickname, read from the app's preferences. Only that field is sent.

### F. Making the house respond (about 13:30–14:30)

With the chair visible to HA, a massage could now:

- turn off the bedroom light, and tell the occupancy logic that a motionless person is still there;
- announce the selected profile, then put the bedroom and bathroom Echos on Do Not Disturb;
- mute the bedroom TV (pausing through Cast had failed);
- forward spoken announcements to a phone while the room is muted;
- show a dashboard card, and raise alerts if reports stop or Bluetooth is left on.

The last addition answered a limit of the chair itself. A profile is easy to forget to switch. The HA Companion app reports which Bluetooth devices each phone is connected to, so HA can tell whose phone is on `4D Orion` and warn when it disagrees with the profile. This was delivered as a patch and checked with sample values; its operation in the house had not been confirmed when this was written.

The phone's view also answered a question from section 7: it knows `4D Orion` as `50:C0:50:00:00:00`, not Android's `22:22:98:00:00:00`. The audio radio really is separate.

### G. Review and tidying

A review by ChatGPT of the finished scripts raised three points. Two were acted on: both scripts now require a checksum-valid frame newer than the last one read, so stale data cannot trigger anything, and the webhook address file is readable only by root. The third, that a nickname could break the JSON, did not reproduce in testing. After reinstalling, a real power cycle passed.

The code, installer, notes and generic HA examples are in a GitHub repository, with history squashed to remove personal details. The log captures were deleted at the owner's request, so figures taken from them can no longer be rechecked from files.

### H. Where it ended up

```mermaid
flowchart LR
    MB["Chair main board"] -->|"status frame in logcat"| BT["btauto.sh"]
    MB -->|"status frame in logcat"| ST["btstatus.sh"]
    BT -->|"69 00 over localhost UDP"| NC["dnake_control"]
    NC --> MB
    ST -->|"webhook, one way"| HA["Home Assistant"]
    PH["Phone Bluetooth sensor"] --> HA
    HA --> HOUSE["Lights, Echos, TV, alerts, dashboard"]
```

Still true or still open:

- The chair still offers root ADB with no password to anything on its network. Nothing here fixed that.
- A firmware update could remove the scripts. `install.sh` puts them back, provided ADB survives the update.
- Not tested: guest mode, the installer's `remove` mode, a mains power cycle, and any second chair.

### I. Analysis: why it took hours

1. **The front door was open.** Unauthenticated root ADB removed the hardest part of most hardware work, getting in.
2. **The vendor left the logs on.** Serial traffic in logcat replaced a logic analyzer.
3. **Actions were timed against data.** One scripted routine by a person at the chair decoded more than further disassembly was likely to.
4. **State came before control.** A toggle is dangerous until the current state is known, and harmless after.
5. **The owner steered.** the owner made the calls that simplified the design (keep HA out of control), noticed what logs cannot (audio returning, a phone still connected), and kept asking "what else?".

Forgetting how to do it turned out to matter less than knowing what was annoying, being willing to run the test, and saying when the result was not good enough.

### J. Corrections to the text above

| Where | Original statement | Correction |
|---|---|---|
| Sections 11–13 | The switch sends `69` plus the requested state, with separate OFF and ON frames | The app always sends `69 00`, a toggle. The `69 01` frame was never observed. (Codex corrected this first.) |
| Section 13 | `dealData` offers a route to state confirmation | State was confirmed from the raw status frame (byte 38). It was not cross-checked against `dealData`. |
| Section 14 | A test was proposed | It was run. Power transitions and `SendCommand` frames were logged. |
| Section 15 | Home Assistant detects state and controls the radio | The chair controls its own radio; HA receives reports only. |
| Section 16 | Command `0x69` carries a Boolean state | It carries `00` in both directions. |
| Section 16 | Bluetooth hardware effect untested; no integration installed | Both done. |
| Section 16, closing | Firmware and startup scripts unchanged | True then. Later, two scripts and two boot lines were added. |
| Conclusion | Not yet a demonstrated fix | Demonstrated on this chair. |
| Introduction | ChatGPT did not administer the chair | True for that phase. Claude Code operated it over ADB with the owner's direction. |
| Codex addendum | Live logs showed the power transitions | They were not in `logcat.txt`, the capture it names. Later captures confirmed them. |
