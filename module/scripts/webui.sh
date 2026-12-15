#!/system/bin/sh
# Single entry point used by the WebUI. Lifecycle actions are queued to the
# root supervisor so the core is never started inside the manager app cgroup.
set -u

MODDIR=${MODDIR:-/data/adb/modules/easytier_minis}
export MODDIR
base=/data/adb/easytier-minis
ctl=$MODDIR/scripts/control.sh
watch=$MODDIR/scripts/netwatch.sh

ensure_watcher() {
    if ! /system/bin/sh "$watch" status 2>/dev/null | grep -q running; then
        /system/bin/sh "$watch" start >/dev/null 2>&1
        sleep 1
    fi
}

# Queue: first line = sequence, remaining lines = command and arguments.
# Answer: first line = "<sequence> <rc>", remaining lines = output.
request_action() {
    seq="$$-$(date +%s)"
    {
        printf '%s\n' "$seq"
        for arg in "$@"; do printf '%s\n' "$arg"; done
    } >"$base/request.tmp" && mv "$base/request.tmp" "$base/request"
    waited=0
    while [ "$waited" -lt 25 ]; do
        if [ -f "$base/response" ]; then
            rseq= rrc=
            read -r rseq rrc <"$base/response"
            if [ "$rseq" = "$seq" ]; then
                sed '1d' "$base/response"
                rm -f "$base/response"
                return "${rrc:-0}"
            fi
        fi
        sleep 1
        waited=$((waited + 1))
    done
    return 124
}

case "${1:-status}" in
    status)
        /system/bin/sh "$MODDIR/scripts/status.sh"
        ;;
    start|stop|restart|follow)
        action=${1}
        ensure_watcher
        request_action "$action"
        rc=$?
        if [ "$rc" -eq 124 ]; then
            case "$action" in
                stop) touch "$base/paused" ;;
                start|restart) rm -f "$base/paused" ;;
            esac
            /system/bin/sh "$ctl" "$action" >/dev/null 2>&1
            /system/bin/sh "$MODDIR/scripts/status.sh"
        fi
        ;;
    autostart)
        case "${2:-}" in
            on)
                /system/bin/sh "$ctl" enable >/dev/null 2>&1
                rm -f "$base/paused"
                /system/bin/sh "$watch" start >/dev/null 2>&1
                ;;
            off)
                /system/bin/sh "$ctl" disable >/dev/null 2>&1
                /system/bin/sh "$watch" stop >/dev/null 2>&1
                ;;
            *) exit 2 ;;
        esac
        /system/bin/sh "$MODDIR/scripts/status.sh"
        ;;
    apply)
        shift
        ensure_watcher
        out=$(request_action apply "$@")
        rc=$?
        if [ "$rc" -eq 124 ]; then
            out=$(/system/bin/sh "$MODDIR/scripts/apply-config.sh" "$@" 2>&1)
            rc=$?
            if [ "$rc" -eq 0 ]; then
                printf '%s\n%s\n' "$out" "$(/system/bin/sh "$MODDIR/scripts/status.sh")"
            else
                printf '%s\n' "$out" >&2
            fi
            exit "$rc"
        fi
        if [ "$rc" -ne 0 ]; then
            printf '%s\n' "$out" >&2
        else
            printf '%s\n' "$out"
        fi
        exit "$rc"
        ;;
    log)
        tail -n "${2:-60}" /data/adb/easytier-minis/logs/ops.log 2>/dev/null
        ;;
    *)
        echo "usage: $0 status|start|stop|restart|follow|autostart on|off|apply ...|log [n]" >&2
        exit 2
        ;;
esac
