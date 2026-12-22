# Osaki Orion Duo 4D: local control and Home Assistant reporting

Scripts and notes for the Android controller built into this massage chair:

- Bluetooth audio turns off when the chair does, so your phone stops playing through it.
- Optionally, the chair reports power, program, time remaining and profile to Home
  Assistant, with example automations.
- [Technical reference](Osaki-Orion-Duo-4D-Technical-Reference.md) and
  [investigation walkthrough](Osaki-Orion-Duo-Investigation-Walkthrough.md).

## The Bluetooth fix

The chair's Bluetooth audio (`4D Orion`) stays connected to your phone after you
turn the chair off, so phone audio can keep playing through an idle chair.
`btauto.sh` runs on the chair's built-in Android controller and turns Bluetooth on
with chair power and off at shutdown. No hub, phone app or extra hardware is needed.

## Before you start

- This is unofficial and tested on **one chair**. It edits a boot script on the
  chair. It may void your warranty, and you use it at your own risk.
- It relies on the chair accepting `adb` over the network **with no password**.
  Anyone on your network can get full control of a chair in that state. Keep it on
  a network you trust, away from guests and the Internet.
- Keep the chair **empty** while installing, removing or rebooting.

You need the chair connected to your Wi-Fi, and a computer on the same network with
`bash` and `adb` (Linux, macOS with `coreutils` for `timeout`, or Windows with WSL).
On Debian or Ubuntu: `sudo apt install adb git`.

## 1. Find the chair's IP address

**From your router (easiest).** Open its list of connected devices. The chair shows
up with a name like `android-1a2b3c4d5e6f7a8b` and a MAC address starting
`78:BE:81`.

**By scanning.** Give the first three parts of your network address. If your
computer is `192.168.1.23`, run:

```sh
./install.sh find 192.168.1
```

It lists every device with the Android debug port (5555) open. TVs and other Android
devices can appear too; the next step refuses anything that is not the chair.

Reserve the address for the chair in your router if you want it to stay the same.

## 2. Install

Replace `CHAIR_IP` with the address you found.

```sh
./install.sh check CHAIR_IP     # changes nothing on the boot partition
./install.sh install CHAIR_IP
adb -s CHAIR_IP:5555 reboot
adb -s CHAIR_IP:5555 shell logcat -d -s btauto
```

About a minute after the reboot, the last command should show a line such as
`chair off, bt=0 ok` (run `adb connect CHAIR_IP:5555` first if it cannot connect).
Then power the chair on and off and watch your phone.

To remove it (and reporting, if installed): `./install.sh remove CHAIR_IP`, then reboot.

## Optional: report status to Home Assistant

`btstatus.sh` is a second, independent script. It posts the chair's status to a
Home Assistant webhook on every change and once a minute. Home Assistant cannot
control the chair through it, and if Home Assistant is down the chair carries on
as normal.

1. Make a random webhook ID, for example `openssl rand -hex 16`.
2. Copy `ha-massage-chair.example.yaml` into your Home Assistant packages, set that
   ID, and restart Home Assistant.
3. Install the script, using your Home Assistant address and port:

```sh
./install.sh report CHAIR_IP http://homeassistant.local:8123/api/webhook/YOUR_ID
adb -s CHAIR_IP:5555 reboot
```

It reports state (`on`, `paused`, `shutting_down`, `off`), Bluetooth, program,
time remaining and the selected profile's nickname. The nickname is the profile
chosen on the chair, which is not necessarily who is sitting in it. Reports travel
as plain HTTP on your network, and the webhook ID works like a password.

### Optional automations

`ha-massage-chair-automations.example.yaml` is a second package that, when a massage
starts, turns off a light, mutes a TV, announces the selected profile and then turns
on Do Not Disturb on nearby Echos, undoing the mute afterwards. It also alerts your
phone if reports stop or Bluetooth is left on. Set your own entity names first.
`ha-massage-chair-extras.example.yaml` has a dashboard card and notes on forwarding
announcements and occupancy.

Things learned while setting this up:

- Home Assistant rejects a package whose file name contains a hyphen.
- Pausing a TV through its Cast entity can fail for content that is not being cast,
  so the example mutes the TV with a switch instead.
- Do Not Disturb also silences urgent announcements on those Echos.
- The reported profile is the one selected on the chair, not who is sitting in it.

## If it does not work

| Problem | Likely cause |
|---|---|
| `adb` cannot connect or there is no root shell | Your firmware does not open network ADB. This method does not work. |
| `check` cannot read the status frame | Different serial log or frame layout. See section 9.4 of the reference and `decode_status.py`. |
| State reads correctly but Bluetooth does not change | Different toggle frame or UDP port. See sections 9.3 and 9.6. |
| Stopped working after a firmware update | The update probably replaced `/dnake/bin/special_init.sh`. Run `install` again. |

## Tested on

Firmware `1.0.4_20250207_Release`, Android 4.4.2, December 2026. The installed
script completed a full chair power off/on cycle after reboot. The `find`, `check`,
`install` and `report` modes have been run; the `remove` mode has not been tested.

## Files

| File | Purpose |
|---|---|
| `btauto.sh` | The script that runs on the chair |
| `install.sh` | Find the chair; check, install or remove the scripts |
| `btstatus.sh` | Optional Home Assistant reporting |
| `ha-massage-chair.example.yaml` | Home Assistant sensors for the reports |
| `ha-massage-chair-automations.example.yaml` | Optional automations |
| `ha-massage-chair-extras.example.yaml` | Dashboard card and other fragments |
| `ha-massage-chair-phone.example.yaml` | Which phone is connected to the chair (Android) |
| `decode_status.py` | Print power and Bluetooth changes from a saved logcat |
| `special_init.sh.orig` | The boot script as it was on the tested chair, for reference |
| `Osaki-Orion-Duo-4D-Technical-Reference.md` | Full investigation notes |

Vendor software is not included. This project is not affiliated with Osaki or DNAKE.

## License

MIT, see [LICENSE](LICENSE). `special_init.sh.orig` is a copy of the manufacturer's boot
script, kept for reference, and is not covered by it.
