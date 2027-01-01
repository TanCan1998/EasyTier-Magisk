#!/system/bin/sh
# EasyTier module installer (KernelSU / SukiSU / Magisk)
# NOTE: this file is sourced by the installer shell — never change shell options here.
if [ -n "${MODPATH:-}" ] && [ -f "$MODPATH/module.prop" ]; then
    MODDIR=$MODPATH
elif [ -f ./module.prop ]; then
    MODDIR=$(pwd)
else
    MODDIR=${0%/*}
fi
STATE=/data/adb/easytier-minis
OLD_LAUNCHER=/data/adb/service.d/95-easytier-minis.sh

ui_print "- EasyTier: 检查运行目录"
mkdir -p "$STATE/logs"
chmod 700 "$STATE" "$STATE/logs"

# 旧的手工部署会与模块 service.sh 重复启动，迁移时移除
if [ -f "$OLD_LAUNCHER" ]; then
    ui_print "- 移除旧的开机脚本 $OLD_LAUNCHER"
    rm -f "$OLD_LAUNCHER"
fi

# 旧的手工部署脚本由模块内的 scripts/ 取代
if [ -f "$STATE/core.pid" ]; then
    read -r old_pid <"$STATE/core.pid" || old_pid=
    case "$old_pid" in
        ''|*[!0-9]*) ;;
        *)
            ui_print "- 停止迁移前的 EasyTier 进程 $old_pid"
            kill "$old_pid" 2>/dev/null || true
            sleep 2
            kill -9 "$old_pid" 2>/dev/null || true
            ;;
    esac
    rm -f "$STATE/core.pid"
fi
ip -4 rule del pref 8999 to 10.173.243.0/24 lookup main 2>/dev/null || true
rm -f "$STATE/control.sh" "$STATE/boot.sh" "$STATE/easytier-core" "$STATE/easytier-cli" "$STATE/control.lock"

if [ ! -f "$STATE/config.toml" ]; then
    ui_print "- 未找到现有配置，写入待配置模板（默认停用）"
    cp "$MODDIR/config.toml.sample" "$STATE/config.toml"
    touch "$STATE/disabled"
else
    # 旧版配置没有自动优选标记块：升级时先迁移，把现有节点划为固定节点，
    # 避免首次自动优选抹掉手填的中继。
    if [ -f "$MODDIR/scripts/peers.sh" ] && ! grep -q '^# >>> auto-peers >>>' "$STATE/config.toml" 2>/dev/null; then
        ui_print "- 迁移配置：拆分固定节点与自动优选节点"
        MODDIR="$MODDIR" EASYTIER_BASE="$STATE" /system/bin/sh "$MODDIR/scripts/peers.sh" migrate >/dev/null 2>&1 ||
            ui_print "- 配置迁移未完成，将在首次刷新时重试"
    fi
fi
chmod 600 "$STATE/config.toml"

chmod 755 "$MODDIR/bin" "$MODDIR/scripts"
chmod 700 "$MODDIR/bin/easytier-core" "$MODDIR/bin/easytier-cli"
chmod 700 "$MODDIR/scripts/"*.sh
chmod 644 "$MODDIR/module.prop"
chmod 755 "$MODDIR/webroot"
chmod 644 "$MODDIR/webroot/"*

ui_print "- 配置：$STATE/config.toml（root:root 0600）"
ui_print "- 完成后可在 WebUI 中启动、查看状态和修改配置"
ui_print "- 升级无需重启手机：守护检测到模块文件变化后会自动重载并重启核心"
