#!/system/bin/sh
# Keep chair Bluetooth in step with chair power: on -> BT on, off -> BT off.
# Acts once per power change, so a manual switch change afterwards is left alone.
# DRY=1 logs instead of sending. ROUNDS=n exits after n polls (for testing).

# Print "<time> <power> <bt>" from the newest status frame, if its checksum is good.
read_state() {
    logcat -d -v time -s dnake_control:I | busybox awk '
        index($0, "<-- ") { line = substr($0, index($0, "<-- ") + 4); stamp = $2 }
        function num(h) { return (index("0123456789ABCDEF", substr(h,1,1)) - 1) * 16 + index("0123456789ABCDEF", substr(h,2,1)) - 1 }
        END {
            n = split(line, r, " "); j = 0
            for (i = 1; i <= n; i++) {
                b = r[i]
                if (b == "5E" && r[i+1] == "7D") { b = "7E"; i++ }
                else if (b == "5E" && r[i+1] == "5D") { b = "5E"; i++ }
                p[j++] = b
            }
            for (i = 1; i <= j - 3; i++) sum += num(p[i])
            if (j == 54 && p[7] == "2D" && sum % 256 == num(p[52]))
                print stamp, p[10], (index("2367ABEF", substr(p[38], 1, 1)) ? 1 : 0)
        }'
}

toggle() {
    if [ "$DRY" = 1 ]; then log -t btauto "dry run: would toggle"; return; fi
    echo -n -e "\x7e\x01\x10\x80\x80\x14\xff\x05\x07\x02\x69\x00\x9b\x7e" |
        /system/xbin/nc -u -w 1 127.0.0.1 10060 &
    pid=$!
    sleep 1
    kill $pid 2>/dev/null
}

seen=""; done_for=""; tries=0; rounds=0
prev=""
while true; do
    set -- $(read_state)
    # Frames arrive about ten times a second. Unless the frame time has moved on
    # since the last poll, the data is stale: ignore it.
    stamp=$1
    if [ -n "$prev" ] && [ -n "$stamp" ] && [ "$stamp" != "$prev" ]; then shift; else set --; fi
    [ -n "$stamp" ] && prev=$stamp
    case "$1" in
        41) now=on;  want=1 ;;
        40|00) now=off; want=0 ;;   # 40 = shutting down, 00 = idle
        *)  now="";  want="" ;;   # unreadable or unknown: wait
    esac
    [ "$DRY" = 1 ] && log -t btauto "power=$1 bt=$2"
    # Require two matching polls before acting.
    if [ -n "$now" ] && [ "$now" = "$seen" ] && [ "$now" != "$done_for" ]; then
        if [ "$2" = "$want" ]; then
            done_for=$now; tries=0
            log -t btauto "chair $now, bt=$2 ok"
        elif [ $tries -lt 3 ]; then
            tries=$((tries + 1))
            log -t btauto "chair $now, bt=$2, toggle attempt $tries"
            toggle
        else
            done_for=$now; tries=0
            log -t btauto "chair $now, giving up"
        fi
    fi
    [ "$now" != "$seen" ] && tries=0
    seen=$now
    rounds=$((rounds + 1))
    [ -n "$ROUNDS" ] && [ $rounds -ge $ROUNDS ] && break
    sleep 1
done
