#!/system/bin/sh
# WebUI status endpoint: one JSON document on stdout.
set -u

MODDIR=${MODDIR:-/data/adb/modules/easytier_minis}
export MODDIR
base=${EASYTIER_BASE:-/data/adb/easytier-minis}
ctl=$MODDIR/scripts/control.sh
cli=${EASYTIER_CLI:-$MODDIR/bin/easytier-cli}
config=$base/config.toml
logfile=$base/logs/ops.log

jesc() {
    printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

# Read [[peer]] uris inside (1) or outside (0) the managed auto-peers block.
peer_uris_kind() {
    awk -v want="$1" '
        /^[[:space:]]*# >>> auto-peers >>>/ { auto = 1; next }
        /^[[:space:]]*# <<< auto-peers <<</ { auto = 0; next }
        ((want == 1) ? !auto : auto) { next }
        /^[[:space:]]*uri[[:space:]]*=[[:space:]]*"/ {
            line = $0
            sub(/^[^"]*"/, "", line)
            sub(/".*$/, "", line)
            if (line != "") print line
        }
    ' "$config" 2>/dev/null
}

# stdin: one plain string per line -> JSON string array.
lines_to_json() {
    first=1
    printf '['
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        [ "$first" -eq 1 ] || printf ','
        printf '"%s"' "$(jesc "$line")"
        first=0
    done
    printf ']'
}

num_or_zero() {
    case "${1:-}" in ''|*[!0-9]*) printf '0' ;; *) printf '%s' "$1" ;; esac
}

toml_str() {
    sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p" "$config" 2>/dev/null | head -n 1
}

toml_bool() {
    if sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*true.*/true/p" "$config" 2>/dev/null | grep -q true; then
        echo true
    else
        echo false
    fi
}

net_dev() {
    ip route get 1.1.1.1 2>/dev/null | sed -n '1s/.* dev \([^ ]*\).*/\1/p'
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

if [ "${1:-}" = --text ]; then
    state=running
    if [ -e "$base/disabled" ]; then
        state=disabled
    elif [ -z "$("$ctl" status 2>/dev/null)" ]; then
        state=stopped
    fi
    printf '状态: %s\n' "$state"
    printf '地址: %s\n' "$(ip -o -4 addr show dev et_home 2>/dev/null | awk '{print $4; exit}')"
    printf '网络: %s (%s)\n' "$(net_dev)" "$(iface_kind "$(net_dev)")"
    printf '对端: %s\n' "$("$cli" -o json peer 2>/dev/null | grep -Ec '"cost": "(p2p|relay)')"
    exit 0
fi

pid=$("$ctl" status 2>/dev/null || true)
ipv4=$(ip -o -4 addr show dev et_home 2>/dev/null | awk '{print $4; exit}')
dev=$(net_dev)
kind=$(iface_kind "$dev")
src=$(ip route get 1.1.1.1 2>/dev/null | sed -n '1s/.* src \([^ ]*\).*/\1/p')

if [ -e "$base/disabled" ]; then
    state=disabled
elif [ -n "$pid" ]; then
    state=running
elif [ -f "$config" ]; then
    state=stopped
else
    state=unconfigured
fi

watcher=false
"$MODDIR/scripts/netwatch.sh" status 2>/dev/null | grep -q running && watcher=true

peers=$("$cli" -o json peer 2>/dev/null | tr -d '\r' | tr '\n' ' ')
case "$peers" in *'['*) : ;; *) peers='[]' ;; esac
[ -n "$peers" ] || peers='[]'

connected=0
total=0
if [ -n "$pid" ]; then
    connected=$("$cli" connector list 2>/dev/null | grep -Ec 'status: Connected')
    total=$("$cli" -o json connector list 2>/dev/null | grep -Ec '"url": "')
fi

secret_set=false
if grep -q '^network_secret[[:space:]]*=[[:space:]]*"' "$config" 2>/dev/null &&
    ! grep -q '^network_secret[[:space:]]*=[[:space:]]*""' "$config" 2>/dev/null; then
    secret_set=true
fi

fixed_json=$(peer_uris_kind 0 | lines_to_json)
auto_json=$(peer_uris_kind 1 | lines_to_json)
required_json=$(sed '/^[[:space:]]*#/d;/^[[:space:]]*$/d' "$base/auto-peers/required-peers" 2>/dev/null | lines_to_json)
next_run=$(num_or_zero "$(cat "$base/auto-peers/next-run" 2>/dev/null)")
last_run=$(num_or_zero "$(cat "$base/auto-peers/last-run" 2>/dev/null)")
last_probe=$(num_or_zero "$(cat "$base/auto-peers/last-probe" 2>/dev/null)")
first_fixed=$(peer_uris_kind 0 | head -n 1)

logs=$(tail -n 8 "$logfile" 2>/dev/null | while IFS= read -r line; do
    printf '"%s",' "$(jesc "$line")"
done)
logs="[${logs%,}]"

printf '{"ok":true,"version":"%s","state":"%s","enabled":%s,"pid":%s,"watcher":%s,' \
    "$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null | head -n 1)" \
    "$state" \
    "$([ -e "$base/disabled" ] && echo false || echo true)" \
    "${pid:-0}" "$watcher"
printf '"tun":{"name":"et_home","ipv4":"%s","up":%s},' "$(jesc "$ipv4")" \
    "$([ -n "$ipv4" ] && echo true || echo false)"
printf '"net":{"iface":"%s","kind":"%s","src":"%s"},' "$(jesc "$dev")" "$kind" "$(jesc "$src")"
printf '"connectors":{"connected":%s,"total":%s},' "${connected:-0}" "${total:-0}"
printf '"config":{"name":"%s","peer":"%s","ipv4":"%s","encryption":%s,"exitNode":%s,"acceptDns":%s,"upnpOff":%s,"secretSet":%s,"fixedPeers":%s,"autoPeers":%s},' \
    "$(jesc "$(toml_str network_name)")" "$(jesc "$first_fixed")" \
    "$(jesc "$(toml_str ipv4)")" "$(toml_bool enable_encryption)" \
    "$(toml_bool enable_exit_node)" "$(toml_bool accept_dns)" \
    "$(toml_bool disable_upnp)" "$secret_set" "$fixed_json" "$auto_json"
printf '"auto":{"nextRun":%s,"lastRun":%s,"lastProbe":%s,"required":%s},' \
    "$next_run" "$last_run" "$last_probe" "$required_json"
printf '"peers":%s,"log":%s}\n' "$peers" "$logs"
