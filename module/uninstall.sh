#!/system/bin/sh
# Stop everything this module started and remove its routing rule.
MODDIR=${MODDIR:-/data/adb/modules/easytier_minis}
STATE=/data/adb/easytier-minis

/system/bin/sh "$MODDIR/scripts/netwatch.sh" stop >/dev/null 2>&1 || true
/system/bin/sh "$MODDIR/scripts/control.sh" stop >/dev/null 2>&1 || true
ip -4 rule del pref 8999 to 10.173.243.0/24 lookup main 2>/dev/null || true
rm -rf "$STATE"
