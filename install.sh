#!/usr/bin/env bash
# Find the chair, then check, install or remove btauto.sh. Needs bash and adb.
#   ./install.sh find    <first three parts of your network, e.g. 192.168.1>
#   ./install.sh check   <chair-ip>   dry run; changes nothing on the boot partition
#   ./install.sh install <chair-ip>
#   ./install.sh report  <chair-ip> <webhook-url>   add Home Assistant reporting
#   ./install.sh remove  <chair-ip>   removes both scripts
# Keep the chair empty while installing, removing or rebooting.
set -euo pipefail

usage() { echo "usage: $0 find <network-prefix> | check|install|remove <chair-ip> | report <chair-ip> <webhook-url>" >&2; exit 2; }
action=${1:-}
if [ "$action" = report ]; then [ $# -eq 3 ] || usage; else [ $# -eq 2 ] || usage; fi

# List hosts with the ADB port open. Works in small batches because large
# bursts of connections can miss hosts on some networks.
if [ "$action" = find ]; then
    echo "Scanning $2.1-254 for port 5555..."
    for i in $(seq 1 254); do
        { timeout 2 bash -c "exec 3<>/dev/tcp/$2.$i/5555" 2>/dev/null && echo "$2.$i"; } &
        [ $((i % 16)) -eq 0 ] && wait
    done
    wait
    echo "Done. Confirm a result with: $0 check <ip>"
    exit 0
fi
D=$2:5555
here=$(cd "$(dirname "$0")" && pwd)
BOOT=/dnake/bin/special_init.sh

sh_() { timeout 30 adb -s "$D" shell "$1" | tr -d '\r'; }

# Old adb shells do not return exit codes, so success is signalled with OK.
must() {
    local out
    out=$(sh_ "{ $1; } && echo OK")
    printf '%s\n' "$out"
    grep -qx OK <<<"$out" || { echo "FAILED on chair: $1" >&2; exit 1; }
}

timeout 15 adb connect "$D"
sh_ id | grep -q 'uid=0' || { echo "no root shell on $D" >&2; exit 1; }

# Refuse to touch a device that is not this kind of chair.
sh_ 'pm list packages' | grep -qx 'package:com.dnake.ifationhome' ||
    { echo "$D is not a supported chair (chair app not found)" >&2; exit 1; }
sh_ "ls /system/xbin/nc $BOOT" | grep -q 'No such file' &&
    { echo "$D lacks /system/xbin/nc or $BOOT; this method will not work" >&2; exit 1; }

# Confirm the script can still read the status frame on this firmware.
check() {
    local mark="check-$$-$RANDOM" out
    timeout 30 adb -s "$D" push "$here/btauto.sh" /data/local/tmp/btauto.sh
    out=$(sh_ "log -t btauto $mark; DRY=1 ROUNDS=3 sh /data/local/tmp/btauto.sh; logcat -d -v time -s btauto; rm /data/local/tmp/btauto.sh" |
        sed -n "/$mark/,\$p")
    printf '%s\n' "$out"
    if ! grep -qE 'power=(41|43|40|00) bt=[01]' <<<"$out"; then
        echo "Cannot read the status frame. Do not install; see section 9.4 of the reference." >&2
        exit 1
    fi
    echo "Status frame read OK."
}

remount() { must "mount -o remount,$1 /dnake/bin"; }

# Copy files to /dnake/bin and start one of them at boot.
# add_boot_script <script> [extra files...]
add_boot_script() {
    local script=$1 f
    trap 'sh_ "sync; mount -o remount,ro /dnake/bin"' EXIT
    remount rw
    # Keep a copy of the boot script as it was before our first change.
    if ! sh_ "cat $BOOT" | grep -qE 'bt(auto|status)\.sh'; then
        must "cat $BOOT > $BOOT.orig"
    fi
    for f in "$@"; do
        timeout 30 adb -s "$D" push "$here/$f" "/dnake/bin/$f"
        # The webhook address is a secret; only the scripts need to be executable.
        case $f in *.sh) mode=0700 ;; *) mode=0600 ;; esac
        must "chmod $mode /dnake/bin/$f"
    done
    if ! sh_ "cat $BOOT" | grep -qF "/dnake/bin/$script "; then
        # The leading blank line guards against a missing final newline.
        must "echo >> $BOOT && echo '/system/bin/sh /dnake/bin/$script </dev/null >/dev/null 2>&1 &' >> $BOOT"
    fi
    sh_ "cat $BOOT"
}

case $action in
check)
    check
    ;;
install)
    check
    add_boot_script btauto.sh
    echo "Installed. Reboot the empty chair:  adb -s $D reboot"
    echo "Then verify:                        adb -s $D shell logcat -d -s btauto"
    ;;
report)
    check
    (umask 077; printf '%s\n' "$3" > "$here/btstatus.url")
    add_boot_script btstatus.sh btstatus.url
    echo "Installed. Reboot the empty chair:  adb -s $D reboot"
    echo "Then verify:                        adb -s $D shell logcat -d -s btstatus"
    ;;
remove)
    trap 'sh_ "sync; mount -o remount,ro /dnake/bin"' EXIT
    remount rw
    # Delete only our line, so later firmware changes to the file are kept.
    must "busybox grep -vE 'bt(auto|status)[.]sh' $BOOT > /data/local/tmp/special_init.new && cat /data/local/tmp/special_init.new > $BOOT"
    must "rm /data/local/tmp/special_init.new && rm -f /dnake/bin/btauto.sh /dnake/bin/btstatus.sh /dnake/bin/btstatus.url"
    sh_ "cat $BOOT"
    echo "Removed. Reboot the empty chair to stop the running copy:  adb -s $D reboot"
    ;;
*)
    usage
    ;;
esac
