#!/system/bin/sh
# Long-lived root supervisor: owns core lifecycle requests from the WebUI,
# follows the active Android network, and heals a dead, frozen or hung core.
set -u
umask 077

MODDIR=${MODDIR:-/data/adb/modules/easytier_minis}
export MODDIR
base=${EASYTIER_BASE:-/data/adb/easytier-minis}
ctl=$MODDIR/scripts/control.sh
cli=${EASYTIER_CLI:-$MODDIR/bin/easytier-cli}
stats=$base/logs/ops.log
pidfile=$base/netwatch.pid
interval=${NETWATCH_INTERVAL:-5}
peers_interval=${AUTO_PEERS_INTERVAL:-3600}
request=$base/request
response=$base/response

mkdir -p "$base/logs" "$base/auto-peers"

log() {
    printf '%s netwatch: %s\n' "$(date '+%F %T')" "$*" >>"$stats"
}

# Fingerprint of the module files loaded by this running instance. An in-place
# module upgrade changes them; the watcher then restarts the core and
# re-executes itself, so upgrades take effect without rebooting the phone.
code_stamp() {
    files="$MODDIR/module.prop $MODDIR/bin/easytier.version $MODDIR/scripts/control.sh $MODDIR/scripts/netwatch.sh $MODDIR/scripts/peers.sh $MODDIR/scripts/apply-config.sh $MODDIR/scripts/status.sh $MODDIR/scripts/webui.sh"
    if command -v md5sum >/dev/null 2>&1; then
        cat $files 2>/dev/null | md5sum | awk '{print $1}'
    else
        cat $files 2>/dev/null | cksum
    fi
}

cgroup_of() {
    sed -n 's/^0::\(.*\)$/\1/p' "/proc/$1/cgroup" 2>/dev/null | head -n 1
}

alive() {
    [ -f "$pidfile" ] || return 1
    read -r p <"$pidfile" || return 1
    case "$p" in ''|*[!0-9]*) return 1 ;; esac
    [ "$p" = "$$" ] && return 1
    [ -r "/proc/$p/cmdline" ] || return 1
    tr '\000' ' ' <"/proc/$p/cmdline" 2>/dev/null | grep -q netwatch.sh
}

# Moving to the root hierarchy keeps the supervisor out of app cgroup freezing.
escape_self() {
    cg=$(cgroup_of "$$")
    [ -n "$cg" ] || return 0
    [ "$cg" = "/" ] && return 0
    [ -w /sys/fs/cgroup/cgroup.procs ] || return 0
    printf '%s\n' "$$" >/sys/fs/cgroup/cgroup.procs 2>/dev/null || true
    log "supervisor left cgroup $cg for $(cgroup_of "$$")"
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
    /system/bin/timeout 4 "$cli" -o json peer 2>/dev/null |
        grep -Ec '"cost": "(p2p|relay)' 2>/dev/null || true
}

# True when a peer listed in auto-peers/required-peers is not visible right now.
required_missing() {
    [ -s "$base/auto-peers/required-peers" ] || return 1
    data=$(/system/bin/timeout 4 "$cli" -o json peer 2>/dev/null | tr -d '\r')
    [ -n "$data" ] || return 0
    while IFS= read -r name; do
        case "$name" in ''|'#'*) continue ;; esac
        printf '%s\n' "$data" | grep -Fq "\"hostname\": \"$name\"" && continue
        printf '%s\n' "$data" | grep -Fq "\"ipv4\": \"$name\"" && continue
        return 0
    done <"$base/auto-peers/required-peers"
    return 1
}

# Escalate when a required peer stays missing: re-sync connectors first, then
# restart the core (mirrors the manual recovery that always works). Runs in
# the background so the request queue keeps being served.
recover_required() {
    checks=$1
    log "required peer missing for $((checks * interval))s; trying follow"
    /system/bin/sh "$ctl" follow >/dev/null 2>&1 || true
    sleep 3
    if ! required_missing; then
        log "required peer recovered after follow"
        return 0
    fi
    log "required peer still missing after follow; restarting core"
    /system/bin/sh "$ctl" restart >/dev/null 2>&1 || true
    sleep 4
    if ! required_missing; then
        log "required peer recovered after restart"
    else
        log "required peer still missing after restart"
    fi
    return 0
}

connector_up() {
    /system/bin/timeout 4 "$cli" connector list 2>/dev/null |
        grep -Ec 'status: Connected' 2>/dev/null || true
}

rpc_ok() {
    /system/bin/timeout 4 "$cli" -o json node >/dev/null 2>&1
}

core_frozen() {
    pid=$1
    cg=$(cgroup_of "$pid")
    [ -n "$cg" ] || return 1
    freeze=/sys/fs/cgroup$cg/cgroup.freeze
    [ -r "$freeze" ] && [ "$(cat "$freeze" 2>/dev/null)" = 1 ]
}

start_daemon() {
    if alive; then return 0; fi
    # spawn.sh leaves an app cgroup before the supervisor starts its loop.
    /system/bin/setsid /system/bin/sh "$MODDIR/scripts/spawn.sh" \
        /system/bin/sh "$0" run </dev/null >/dev/null 2>&1 &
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

# A WebUI action is queued as: sequence number, then one line per argument.
# The supervisor executes it in its own cgroup and answers with a status JSON.
handle_request() {
    [ -f "$request" ] || return 0
    mv "$request" "$base/request.run" 2>/dev/null || return 0
    set --
    seq=
    {
        IFS= read -r seq || seq=
        while IFS= read -r arg; do
            set -- "$@" "$arg"
        done
    } <"$base/request.run"
    rm -f "$base/request.run"
    [ -n "$seq" ] || return 0

    cmd=${1:-}
    [ $# -gt 0 ] && shift
    rc=0
    body=
    case "$cmd" in
        start)
            rm -f "$base/paused"
            /system/bin/sh "$ctl" start >/dev/null 2>&1 || rc=1
            body=$(/system/bin/sh "$MODDIR/scripts/status.sh")
            ;;
        stop)
            touch "$base/paused"
            /system/bin/sh "$ctl" stop >/dev/null 2>&1 || rc=1
            body=$(/system/bin/sh "$MODDIR/scripts/status.sh")
            ;;
        restart)
            rm -f "$base/paused"
            /system/bin/sh "$ctl" restart >/dev/null 2>&1 || rc=1
            body=$(/system/bin/sh "$MODDIR/scripts/status.sh")
            ;;
        follow)
            /system/bin/sh "$ctl" follow >/dev/null 2>&1 || rc=1
            body=$(/system/bin/sh "$MODDIR/scripts/status.sh")
            ;;
        apply)
            saved=$(/system/bin/sh "$MODDIR/scripts/apply-config.sh" "$@" 2>&1) || rc=$?
            [ "$rc" -eq 0 ] && body="$saved
$(/system/bin/sh "$MODDIR/scripts/status.sh")" || body="$saved"
            ;;
        *)
            rc=2
            body="unknown request: $cmd"
            ;;
    esac
    {
        printf '%s %s\n' "$seq" "$rc"
        [ -n "$body" ] && printf '%s\n' "$body"
    } >"$base/response.tmp" && mv "$base/response.tmp" "$response"
    log "request: $cmd (rc $rc)"
}

run_loop() {
    escape_self
    last=$(net_sig)
    miss=0
    rpc_miss=0
    req_miss=0
    last_guard=0
    last_recover=0
    disabled_ticks=0
    tick=0
    stamp=$(code_stamp)
    iface=$(printf '%s\n' "$last" | cut -d'|' -f1)
    log "watching: ${last:-no-network} ($(iface_kind "$iface")) cgroup $(cgroup_of "$$")"
    while :; do
        handle_request
        [ -e "$base/netwatch.stop" ] && break
        if [ -e "$base/disabled" ]; then
            disabled_ticks=$((disabled_ticks + 1))
            [ "$disabled_ticks" -ge 6 ] && exit 0
            sleep 1
            continue
        fi
        disabled_ticks=0

        # Pick up an in-place module upgrade: wait for the new files to settle,
        # restart the core (new binary/config) and hand over to the new watcher.
        if [ "$((tick % 6))" -eq 0 ] && [ -n "$stamp" ]; then
            new_stamp=$(code_stamp)
            if [ -n "$new_stamp" ] && [ "$new_stamp" != "$stamp" ]; then
                sleep 2
                if [ "$(code_stamp)" = "$new_stamp" ]; then
                    log "module files changed; reloading watcher and core"
                    /system/bin/sh "$ctl" restart >/dev/null 2>&1 || true
                    exec /system/bin/sh "$MODDIR/scripts/netwatch.sh" run
                fi
            fi
        fi

        if [ "$((tick % interval))" -eq 0 ]; then
            sig=$(net_sig)
            if [ -n "$sig" ] && [ "$sig" != "$last" ]; then
                if [ -n "$last" ]; then
                    log "network switched: ${last} -> $sig"
                    [ -e "$base/paused" ] || /system/bin/sh "$ctl" restart >/dev/null 2>&1
                    miss=0
                    rpc_miss=0
                elif [ ! -e "$base/paused" ]; then
                    /system/bin/sh "$ctl" start >/dev/null 2>&1
                fi
                # Network path changed: re-probe public relays soon.
                printf '%s\n' "$(( $(date +%s) + 15 ))" >"$base/auto-peers/next-run"
                last=$sig
            fi

            pid=$(/system/bin/sh "$ctl" status 2>/dev/null || true)
            if [ -z "$pid" ]; then
                if [ ! -e "$base/paused" ]; then
                    miss=$((miss + 1))
                    if [ "$miss" -ge 3 ]; then
                        log "core not running; starting"
                        /system/bin/sh "$ctl" start >/dev/null 2>&1
                        miss=0
                    fi
                fi
                rpc_miss=0
            elif core_frozen "$pid"; then
                log "core $pid frozen in cgroup $(cgroup_of "$pid"); restarting"
                /system/bin/sh "$ctl" restart >/dev/null 2>&1
                miss=0
                rpc_miss=0
            elif ! rpc_ok; then
                rpc_miss=$((rpc_miss + 1))
                if [ "$rpc_miss" -ge 2 ]; then
                    log "core $pid RPC timed out; restarting"
                    /system/bin/sh "$ctl" restart >/dev/null 2>&1
                    miss=0
                    rpc_miss=0
                fi
            else
                rpc_miss=0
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
                # Watch the peers listed in auto-peers/required-peers: when one
                # stays missing, pull the relay re-probe forward (at most once
                # per retry window) instead of waiting for the hourly slot.
                # Still missing after recover_checks? Escalate to follow, then
                # to a core restart, at most once per recover_cooldown.
                if [ -s "$base/auto-peers/required-peers" ]; then
                    if required_missing; then
                        req_miss=$((req_miss + 1))
                        now_req=$(date +%s)
                        if [ "$req_miss" -ge 6 ] && [ $((now_req - last_guard)) -ge "${AUTO_PEERS_RETRY:-600}" ]; then
                            last_guard=$now_req
                            log "required peer missing; scheduling relay re-probe"
                            printf '%s\n' "$((now_req + 5))" >"$base/auto-peers/next-run"
                        fi
                        if [ "$req_miss" -ge "${AUTO_PEERS_RECOVER_CHECKS:-24}" ] &&
                            [ $((now_req - last_recover)) -ge "${AUTO_PEERS_RECOVER_COOLDOWN:-300}" ]; then
                            last_recover=$now_req
                            req_miss=0
                            recover_required "${AUTO_PEERS_RECOVER_CHECKS:-24}" &
                        fi
                    else
                        [ "$req_miss" -gt 0 ] && log "required peer back online"
                        req_miss=0
                    fi
                fi
            fi

            # Periodic relay check: peers.sh decides from relay health whether a
            # full probe is needed (it records the next due time itself).
            now=$(date +%s)
            next_pr=$(cat "$base/auto-peers/next-run" 2>/dev/null || echo 0)
            case "$next_pr" in ''|*[!0-9]*) next_pr=0 ;; esac
            if [ "$now" -ge "$next_pr" ] && [ ! -e "$base/paused" ] && [ ! -e "$base/netwatch.stop" ]; then
                printf '%s\n' "$((now + peers_interval))" >"$base/auto-peers/next-run"
                log "auto peers check triggered"
                /system/bin/setsid /system/bin/sh "$MODDIR/scripts/peers.sh" check \
                    </dev/null >/dev/null 2>&1 &
            fi
        fi
        tick=$((tick + 1))
        sleep 1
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
