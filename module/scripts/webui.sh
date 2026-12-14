#!/system/bin/sh
# Single entry point used by the WebUI.
set -u

MODDIR=${MODDIR:-/data/adb/modules/easytier_minis}
export MODDIR
ctl=$MODDIR/scripts/control.sh

case "${1:-status}" in
    status)
        /system/bin/sh "$MODDIR/scripts/status.sh"
        ;;
    start)
        /system/bin/sh "$ctl" start >/dev/null 2>&1
        /system/bin/sh "$MODDIR/scripts/netwatch.sh" start >/dev/null 2>&1
        /system/bin/sh "$MODDIR/scripts/status.sh"
        ;;
    stop)
        /system/bin/sh "$ctl" stop >/dev/null 2>&1
        /system/bin/sh "$MODDIR/scripts/status.sh"
        ;;
    restart)
        /system/bin/sh "$ctl" restart >/dev/null 2>&1
        /system/bin/sh "$MODDIR/scripts/status.sh"
        ;;
    follow)
        /system/bin/sh "$ctl" follow >/dev/null 2>&1
        /system/bin/sh "$MODDIR/scripts/status.sh"
        ;;
    autostart)
        case "${2:-}" in
            on)
                /system/bin/sh "$ctl" enable >/dev/null 2>&1
                /system/bin/sh "$MODDIR/scripts/netwatch.sh" start >/dev/null 2>&1
                ;;
            off)
                /system/bin/sh "$ctl" disable >/dev/null 2>&1
                /system/bin/sh "$MODDIR/scripts/netwatch.sh" stop >/dev/null 2>&1
                ;;
            *) exit 2 ;;
        esac
        /system/bin/sh "$MODDIR/scripts/status.sh"
        ;;
    apply)
        shift
        /system/bin/sh "$MODDIR/scripts/apply-config.sh" "$@" || exit 1
        /system/bin/sh "$MODDIR/scripts/status.sh"
        ;;
    log)
        tail -n "${2:-60}" /data/adb/easytier-minis/logs/ops.log 2>/dev/null
        ;;
    *)
        echo "usage: $0 status|start|stop|restart|follow|autostart on|off|apply ...|log [n]" >&2
        exit 2
        ;;
esac
