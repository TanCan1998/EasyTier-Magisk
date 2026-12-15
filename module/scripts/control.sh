#!/system/bin/sh
# Lifecycle controller for the EasyTier core.
set -eu
umask 077

MODDIR=${MODDIR:-/data/adb/modules/easytier_minis}
export MODDIR
base=/data/adb/easytier-minis
core=$MODDIR/bin/easytier-core
cli=$MODDIR/bin/easytier-cli
config=$base/config.toml
iface=et_home
cidr=10.173.243.0/24
priority=8999
logfile=$base/logs/ops.log
lockfile=$base/control.lock

mkdir -p "$base/logs"
chmod 700 "$base" "$base/logs" 2>/dev/null || true
exec 9>"$lockfile"
flock -x 9 9>&9

log() {
    printf '%s %s\n' "$(date '+%F %T')" "$*" >>"$logfile"
    lines=$(wc -l <"$logfile" 2>/dev/null || echo 0)
    if [ "${lines:-0}" -gt 600 ]; then
        tail -n 400 "$logfile" >"$logfile.tmp" && mv "$logfile.tmp" "$logfile"
    fi
}

running_pid() {
    [ -f "$base/core.pid" ] || return 1
    read -r pid <"$base/core.pid" || return 1
    case "$pid" in ''|*[!0-9]*) return 1 ;; esac
    exe=$(readlink "/proc/$pid/exe" 2>/dev/null) || return 1
    case "$exe" in
        "$core"|"$base/easytier-core") ;;
        *) return 1 ;;
    esac
    printf '%s\n' "$pid"
}

tun_ready() {
    ip -o -4 addr show dev "$iface" 2>/dev/null | grep -Fq '10.173.243.2/24'
}

# Peer target comes from config.toml so the URL stays the single source of truth.
peer_uri() {
    sed -n 's/^[[:space:]]*uri[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$config" 2>/dev/null | head -n 1
}

split_peer() {
    uri=$(peer_uri)
    hostport=${uri#*://}
    host=${hostport%:*}
    port=${hostport##*:}
    case "$port" in ''|*[!0-9]*) port=11010 ;; esac
    printf '%s %s\n' "$host" "$port"
}

# The Android core ships its own resolver and fails on this relay's domain,
# while Android's resolver works. Resolve through Android and attach the IP.
resolve_host() {
    host=$1
    address=$(timeout 4 ping -n -c 1 -W 1 "$host" 2>/dev/null |
        sed -n '1s/^PING [^ ]* (\([0-9.]*\)).*/\1/p')
    [ -n "$address" ] || return 1
    printf '%s\n' "$address"
}

connector_state() {
    "$cli" -o json connector list 2>/dev/null || "$cli" connector list 2>/dev/null || true
}

connect_relay() {
    running_pid >/dev/null || return 1
    canonical=$(peer_uri)
    set -- $(split_peer)
    host=$1
    port=$2
    address=$(resolve_host "$host") || {
        log "relay resolve failed: $host"
        return 1
    }
    # Drop runtime IP connectors that no longer match, keep the canonical URL.
    connector_state | sed -n 's/.*"url": "\([^"]*\)".*/\1/p' | while read -r url; do
        case "$url" in
            "tcp://$address:$port"|"$canonical"|"") continue ;;
            tcp://*)
                "$cli" connector remove "$url" >/dev/null 2>&1 && log "connector removed: $url"
                ;;
        esac
    done
    if connector_state | grep -Fq "\"tcp://$address:$port\""; then
        return 0
    fi
    if "$cli" connector add "tcp://$address:$port" >/dev/null 2>&1; then
        log "connector added: tcp://$address:$port ($host)"
        return 0
    fi
    log "connector add failed: tcp://$address:$port"
    return 1
}

stop_core() {
    ip -4 rule del pref "$priority" to "$cidr" lookup main 2>/dev/null || true
    if pid=$(running_pid); then
        victim=$pid
        kill "$pid" 2>/dev/null || true
        for _ in 1 2 3 4 5; do
            running_pid >/dev/null || break
            sleep 1
        done
        if pid=$(running_pid); then kill -KILL "$pid" 2>/dev/null || true; fi
        log "core stopped (pid $victim)"
    fi
    rm -f "$base/core.pid"
}

start_core() {
    [ ! -e "$base/disabled" ] || return 0
    [ -f "$config" ] || { log "start aborted: config missing"; return 1; }
    [ "${1:-}" = force ] || [ "$(stat -c '%u:%g:%a' "$config")" = 0:0:600 ] || {
        log "start aborted: config permissions"
        return 1
    }
    if running_pid >/dev/null; then
        connect_relay || true
        return 0
    fi
    [ -e /dev/net/tun ] || { mkdir -p /dev/net; ln -s /dev/tun /dev/net/tun 2>/dev/null || true; }
    if ip link show dev "$iface" >/dev/null 2>&1; then
        log "stale $iface present, removing"
        ip link del "$iface" 2>/dev/null || true
    fi
    ip -4 rule del pref "$priority" to "$cidr" lookup main 2>/dev/null || true

    # spawn.sh leaves the caller's app cgroup first, otherwise a WebUI-triggered
    # core is frozen by Android as soon as the manager goes to the background.
    /system/bin/setsid /system/bin/sh "$MODDIR/scripts/spawn.sh" "$core" \
        --disable-env-parsing --rpc-portal 127.0.0.1:15888 \
        -c "$config" </dev/null >/dev/null 2>&1 9>&- &
    printf '%s\n' "$!" >"$base/core.pid"

    for _ in $(seq 1 25); do
        if tun_ready; then
            if ip -4 rule add pref "$priority" to "$cidr" lookup main; then
                log "core started (pid $(cat "$base/core.pid"))"
                connect_relay || true
                return 0
            fi
            break
        fi
        sleep 1
        running_pid >/dev/null || break
    done
    stop_core
    log "core failed to initialize its TUN"
    return 1
}

case "${1:-status}" in
    start) start_core ;;
    stop) stop_core ;;
    restart)
        stop_core
        sleep 1
        start_core
        ;;
    follow)
        # Re-evaluate the current network without tearing the tunnel down.
        if running_pid >/dev/null; then
            connect_relay && log "relay refreshed for current network"
        fi
        ;;
    enable)
        rm -f "$base/disabled"
        log "autostart enabled"
        ;;
    disable)
        touch "$base/disabled"
        stop_core
        log "autostart disabled"
        ;;
    status)
        running_pid
        ;;
    tun)
        tun_ready && echo "$iface 10.173.243.2/24"
        ;;
    *)
        echo "usage: $0 start|stop|restart|follow|enable|disable|status|tun" >&2
        exit 2
        ;;
esac
