#!/system/bin/sh
# Runs at late_start by KernelSU/SukiSU/Magisk.
MODDIR=${MODDIR:-/data/adb/modules/easytier_minis}
export MODDIR
STATE=/data/adb/easytier-minis

[ -d "$MODDIR/scripts" ] || exit 0

# Keep boot work out of the manager's service timeout: re-exec detached.
if [ "${1:-}" != detached ]; then
    /system/bin/setsid /system/bin/sh "$0" detached </dev/null >/dev/null 2>&1 &
    exit 0
fi

for i in $(seq 1 60); do
    [ "$(getprop sys.boot_completed)" = 1 ] && break
    sleep 2
done

mkdir -p "$STATE/logs"
chmod 700 "$STATE" "$STATE/logs" 2>/dev/null

/system/bin/sh "$MODDIR/scripts/control.sh" start >>"$STATE/logs/ops.log" 2>&1 || true
/system/bin/sh "$MODDIR/scripts/netwatch.sh" start >>"$STATE/logs/ops.log" 2>&1 || true
