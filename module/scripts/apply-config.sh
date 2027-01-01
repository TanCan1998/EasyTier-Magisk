#!/system/bin/sh
# Apply WebUI form values to the root-only TOML, then validate with the core.
set -eu
umask 077

MODDIR=${MODDIR:-/data/adb/modules/easytier_minis}
export MODDIR
base=${EASYTIER_BASE:-/data/adb/easytier-minis}
config=$base/config.toml
core=${EASYTIER_CORE:-$MODDIR/bin/easytier-core}
logfile=$base/logs/ops.log

fail() {
    printf '%s\n' "$1" >&2
    exit 1
}

[ -f "$config" ] || fail "配置文件不存在"

# Older configs keep every peer in one flat list; split fixed peers from the
# automatic block before editing so a save cannot wipe auto-selected relays.
if [ -f "$MODDIR/scripts/peers.sh" ]; then
    /system/bin/sh "$MODDIR/scripts/peers.sh" migrate >/dev/null 2>&1 || true
fi

tmp=$(mktemp "$base/.config.XXXXXX")
trap 'rm -f "$tmp"' EXIT
cp "$config" "$tmp"

# Fixed peer URLs (outside the managed auto-peers block) of a given file.
fixed_uris_of() {
    awk '
        /^[[:space:]]*# >>> auto-peers >>>/ { auto = 1; next }
        /^[[:space:]]*# <<< auto-peers <<</ { auto = 0; next }
        auto { next }
        /^[[:space:]]*uri[[:space:]]*=[[:space:]]*"/ {
            line = $0
            sub(/^[^"]*"/, "", line)
            sub(/".*$/, "", line)
            if (line != "") print line
        }
    ' "$1" 2>/dev/null
}

set_value() {
    sed -i "s|^[[:space:]]*$1[[:space:]]*=.*|$1 = $2|" "$tmp"
}

changed=""

for arg in "$@"; do
    key=${arg%%=*}
    val=${arg#*=}
    case "$key" in
        name)
            [ ${#val} -ge 1 ] && [ ${#val} -le 64 ] || fail "网络名长度需在 1-64 之间"
            case "$val" in *[!A-Za-z0-9._-]*) fail "网络名只允许字母、数字和 . _ -" ;; esac
            set_value network_name "\"$val\""
            changed="$changed name" ;;
        peer)
            # Fixed peers: comma or whitespace separated, may be empty when the
            # auto-selected relays are enough. They live outside the managed
            # block and are never rewritten by peers.sh.
            raw=$(printf '%s' "$val" | tr ',	 ' '\n\n\n')
            list_file=$base/.fixedlist.$$
            : >"$list_file"
            for one in $raw; do
                if ! printf '%s' "$one" | grep -Eq '^(tcp|udp|ws|wss|wg)://[A-Za-z0-9._:-]+:[0-9]{1,5}$'; then
                    rm -f "$list_file"
                    fail "固定节点格式应为 tcp://host:port，多个用逗号分隔"
                fi
                grep -Fxq "$one" "$list_file" || printf '%s\n' "$one" >>"$list_file"
            done
            cur_file=$base/.fixedcur.$$
            fixed_uris_of "$tmp" >"$cur_file"
            if ! cmp -s "$cur_file" "$list_file"; then
                awk -v fl="$list_file" '
                    BEGIN {
                        while ((getline u < fl) > 0) {
                            if (u == "") continue
                            add = add "[[peer]]\nuri = \"" u "\"\n\n"
                        }
                        close(fl)
                        inserted = 0
                        skip = 0
                    }
                    /^[[:space:]]*# >>> auto-peers >>>/ {
                        skip = 0
                        in_auto = 1
                        if (!inserted) { printf "%s", add; inserted = 1 }
                        print
                        next
                    }
                    in_auto {
                        print
                        if (/^[[:space:]]*# <<< auto-peers <<</) in_auto = 0
                        next
                    }
                    /^[[:space:]]*\[\[peer\]\][[:space:]]*$/ { skip = 1; next }
                    skip && /^[[:space:]]*\[/ { skip = 0 }
                    skip { next }
                    !inserted && /^[[:space:]]*\[flags\]/ { printf "%s", add; inserted = 1 }
                    { print }
                    END { if (!inserted) printf "\n%s", add }
                ' "$tmp" >"$tmp.peer" && mv "$tmp.peer" "$tmp"
                changed="$changed peer"
            fi
            rm -f "$cur_file" "$list_file" ;;
        ipv4)
            printf '%s' "$val" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}\/([0-9]|[12][0-9]|3[0-2])$' || fail "虚拟 IPv4 需为地址/掩码"
            printf '%s' "$val" | awk -F'[./]' '{for(i=1;i<=4;i++) if ($i>255) exit 1}' || fail "IPv4 段超出范围"
            set_value ipv4 "\"$val\""
            changed="$changed ipv4" ;;
        secret)
            [ -n "$val" ] || continue
            [ ${#val} -ge 16 ] && [ ${#val} -le 128 ] || fail "密钥长度需在 16-128 之间"
            case "$val" in *'"'*|*'\'*) fail "密钥不能包含引号或反斜杠" ;; esac
            case "$val" in *[!A-Za-z0-9+/=_-]*) fail "密钥含不支持的字符" ;; esac
            set_value network_secret "\"$val\""
            changed="$changed secret" ;;
        encryption) set_value enable_encryption "$val"; changed="$changed encryption" ;;
        exitNode) set_value enable_exit_node "$val"; changed="$changed exit" ;;
        acceptDns) set_value accept_dns "$val"; changed="$changed dns" ;;
        upnp) set_value disable_upnp "$val"; changed="$changed upnp" ;;
        *) fail "未知字段 $key" ;;
    esac
done

[ -n "$changed" ] || fail "没有需要保存的内容"
chmod 600 "$tmp"
"$core" --disable-env-parsing -c "$tmp" --check-config >/dev/null 2>&1 || fail "核心拒绝了新配置，未保存"

mv "$tmp" "$config"
trap - EXIT
chmod 600 "$config"
printf '%s %s\n' "$(date '+%F %T')" "config updated:$changed" >>"$logfile"
if [ ! -e "$base/disabled" ] && [ -n "$("$MODDIR/scripts/control.sh" status 2>/dev/null)" ]; then
    /system/bin/sh "$MODDIR/scripts/control.sh" restart >/dev/null 2>&1 || true
fi
printf '%s\n' "SAVED"
