#!/system/bin/sh
# KernelSU action button: quick status / toggle.
MODDIR=${MODDIR:-/data/adb/modules/easytier_minis}
export MODDIR
STATE=/data/adb/easytier-minis

echo "EasyTier"
echo "--------"
/system/bin/sh "$MODDIR/scripts/status.sh" --text 2>/dev/null || echo "状态不可用"
echo
tail -n 5 "$STATE/logs/ops.log" 2>/dev/null
