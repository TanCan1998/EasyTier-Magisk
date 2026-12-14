#!/system/bin/sh
# Follows the active Android network: on WiFi/mobile switches the core is
# restarted so sockets rebind, and the relay IP is re-resolved. Also heals a
# dead core or a stale connection.
set -u
umask 077

MODDIR=${MODDIR:-/data/adb/modules/easytier_minis}
export MODDIR
base=/data/adb/easytier-minis
ctl=$MODDIR/scripts/control.sh
cli=$MODDIR/bin/easytier-cli
stats=$base/logs/ops.log
pidfile=$base/netwatch.pid
interval=${NETWATCH_INTERVAL:-5}

mkdir -p "$base/logs"

log() {
    printf '%s netwatch: %s\n' "$(date '+%F %T')" "$*" >>"$stats"
}

alive() {
    [ -f "$pidfile" ] || return 1
    read -r p <"$pidfile" || return 1
    case "$p" in ''|*[!0-9]*) return 1 ;; esac
    [ "$p" = "$$" ] && return 1
    [ -r "/proc/$p/cmdline" ] || return 1
    tr '\000' ' ' <"/proc/$p/cmdline" 2>/dev/null | grep -q netwatch.sh
}

# Interface, source address and gateway of the current default path.
net_sig() {
    line=$(ip route get 1.1.1.1 2>/dev/null | head -n 1)
    dev=$(printf '%s\n' "$line" | sed -n 's/.* dev \([^ ]*\).*/\1/p')
    src=$(printf '%s\n' "$line" | sed -n 's/.* src \([^ ]*\).*/\1/p')
    via=$(printf '%s\n' "$line" | sed -n 's/.* via \([^ ]*\).*/\1/p')
    [ -n "$dev" ] && printf '%s|%s|%s\n' "$dev" "$src" "$via"
}

iface_kind() {
    case "$1" in
        wlan*|swlan*|ap*) echo wifi ;;
        rmnet*|ccmni*|pdp*) echo mobile ;;
        eth*|usb*|rndis*) echo ethernet ;;
        '') echo none ;;
        *) echo other ;;
    esac
}

peer_count() {
    "$cli" -o json peer 2>/dev/null |
        grep -Ec '"cost": "(p2p|relay)' 2>/dev/null || true
}

connector_up() {
    "$cli" -o json connector list 2>/dev/null | grep -Ec '"status": 0[,]?$' 2>/dev/null || true
}

start_daemon() {
    if alive; then return 0; fi
    /system/bin/setsid /system/bin/sh "$0" run </dev/null >/dev/null 2>&1 &
    printf '%s\n' "$!" >"$pidfile"
    log "watcher started (pid $!)"
}

stop_daemon() {
    if [ -f "$pidfile" ]; then
        read -r p <"$pidfile" 2>/dev/null || p=
        case "$p" in
            ''|*[!0-9]*) ;;
            *)
                tr '\000' ' ' <"/proc/$p/cmdline" 2>/dev/null | grep -q netwatch.sh &&
                    kill "$p" 2>/dev/null && log "watcher stopped (pid $p)"
                ;;
        esac
        rm -f "$pidfile"
    fi
    pkill -f "$MODDIR/scripts/netwatch.sh run" 2>/dev/null || true
}

run_loop() {
    last=$(net_sig)
    miss=0
    disabled_ticks=0
    iface=$(printf '%s\n' "$last" | cut -d'|' -f1)
    log "watching: ${last:-no-network} ($(iface_kind "$iface"))"
    while :; do
        [ -e "$base/netwatch.stop" ] && break
        if [ -e "$base/disabled" ]; then
            disabled_ticks=$((disabled_ticks + 1))
            [ "$disabled_ticks" -ge 6 ] && exit 0
            sleep "$interval"
            continue
        fi
        disabled_ticks=0
        sig=$(net_sig)
        if [ -n "$sig" ] && [ "$sig" != "$last" ]; then
            if [ -n "$last" ]; then
                log "network switched: ${last} -> $sig"
                /system/bin/sh "$ctl" restart >/dev/null 2>&1
                miss=0
            else
                /system/bin/sh "$ctl" start >/dev/null 2>&1
            fi
            last=$sig
        fi

        if ! /system/bin/sh "$ctl" status >/dev/null 2>&1; then
            miss=$((miss + 1))
            if [ "$miss" -ge 3 ]; then
                log "core not running; starting"
                /system/bin/sh "$ctl" start >/dev/null 2>&1
                miss=0
            fi
        else
            peers=$(peer_count)
            up=$(connector_up)
            if [ "${peers:-0}" -eq 0 ] && [ "${up:-0}" -gt 0 ]; then
                miss=$((miss + 1))
                if [ "$miss" -ge 4 ]; then
                    log "stale connection (connectors up, no peers); refreshing"
                    /system/bin/sh "$ctl" follow >/dev/null 2>&1
                    sleep 2
                    [ "$(peer_count)" -gt 0 ] || /system/bin/sh "$ctl" restart >/dev/null 2>&1
                    miss=0
                fi
            else
                [ "${peers:-0}" -gt 0 ] && miss=0
            fi
        fi
        sleep "$interval"
    done
    log "watcher exiting"
}

case "${1:-start}" in
    start) start_daemon ;;
    stop) stop_daemon ;;
    status)
        if alive; then echo "running"; else echo "stopped"; fi
        ;;
    run) run_loop ;;
    *) echo "usage: $0 start|stop|status|run" >&2; exit 2 ;;
esac
