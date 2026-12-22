#!/system/bin/sh
# Report chair status to a Home Assistant webhook: on every change, and again every
# BEAT seconds. Read-only toward the chair. Runs separately from btauto.sh, so an
# unreachable HA cannot affect the chair. Nothing is queued or retried.
# URL comes from $URL, or from btstatus.url beside this script.
# ROUNDS=n exits after n polls (for testing).

[ -n "$URL" ] || URL=$(cat "${0%/*}/btstatus.url")
BEAT=${BEAT:-60}

# Print "<time> <power> <bt> <program> <seconds left>" from the newest status
# frame, if its checksum is good.
read_state() {
    logcat -d -v time -s dnake_control:I | busybox awk '
        function num(h) { return (index("0123456789ABCDEF", substr(h,1,1)) - 1) * 16 + index("0123456789ABCDEF", substr(h,2,1)) - 1 }
        index($0, "<-- ") { line = substr($0, index($0, "<-- ") + 4); stamp = $2 }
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
                print stamp, p[10], (index("2367ABEF", substr(p[38], 1, 1)) ? 1 : 0), num(p[12]), num(p[40]) * 60 + num(p[41])
        }'
}

# Program numbers and names, from the chair app.
program_name() {
    case "$1" in
        0) echo none ;; 1) echo Demo ;; 2) echo "Smart Care" ;;
        3) echo "Neck and Shoulder" ;; 4) echo "Thai Stretch" ;;
        5) echo "Body Circulation" ;; 6) echo Care ;; 7) echo "Deep Tissue" ;;
        8) echo Gentle ;; 9) echo Relax ;; 10) echo "Lumbar Care" ;;
        11) echo Recover ;; 12) echo Calm ;; 13) echo "Energetic Morning" ;;
        14) echo Revitalize ;; 15) echo Fatigue ;; 16) echo "Sweet Dreams" ;;
        17) echo Metal ;; 18) echo Wood ;; 19) echo Water ;; 20) echo Fire ;;
        21) echo Earth ;; 100) echo "Pain Massage" ;;
        101) echo "Custom Massage" ;; 102) echo "Manual Massage" ;;
        *) echo "Program $1" ;;
    esac
}

# Nickname of the signed-in profile; no other profile field is read out.
PREFS=/data/data/com.dnake.ifationhome/shared_prefs/5623A_pad_7.xml
user_name() {
    busybox awk '
        /name="tourist" value="true"/ { guest = 1 }
        /name="user">/ {
            m = "&quot;nickName&quot;:&quot;"; i = index($0, m)
            if (i) {
                s = substr($0, i + length(m)); j = index(s, "&quot;")
                if (j) name = substr(s, 1, j - 1)
            }
        }
        END {
            if (guest) name = "Guest"
            gsub(/&apos;/, "\047", name); gsub(/&amp;/, "\\&", name)
            gsub(/\\/, "", name)
            print name
        }' "$PREFS" 2>/dev/null
}

last=""; last_time=0; rounds=0
prev=""
while true; do
    set -- $(read_state)
    # Frames arrive about ten times a second. Unless the frame time has moved on
    # since the last poll, the data is stale: ignore it.
    stamp=$1
    if [ -n "$prev" ] && [ -n "$stamp" ] && [ "$stamp" != "$prev" ]; then shift; else set --; fi
    [ -n "$stamp" ] && prev=$stamp
    case "$1" in
        41) state=on ;;
        43) state=paused ;;
        40) state=shutting_down ;;
        00) state=off ;;
        *)  state="" ;;    # unreadable or unknown: send nothing
    esac
    if [ -n "$state" ]; then
        if [ "$2" = 1 ]; then bt=true; else bt=false; fi
        name=$(program_name $3)
        # The countdown alone does not trigger a send; the heartbeat refreshes it.
        user=$(user_name)
        key="$state $bt $3 $user"
        now=$(busybox date +%s)
        if [ "$key" != "$last" ] || [ $((now - last_time)) -ge $BEAT ]; then
            body="{\"state\":\"$state\",\"bluetooth\":$bt,\"program\":\"$name\",\"remaining\":$4,\"user\":\"$user\"}"
            code=$(/dnake/bin/curl -s -o /dev/null -w '%{http_code}' \
                --connect-timeout 2 --max-time 5 \
                -H 'Content-Type: application/json' -d "$body" "$URL")
            log -t btstatus "sent state=$state bt=$bt program=$3 http=$code"
            last=$key; last_time=$now
        fi
    fi
    rounds=$((rounds + 1))
    [ -n "$ROUNDS" ] && [ $rounds -ge $ROUNDS ] && break
    sleep 2
done
