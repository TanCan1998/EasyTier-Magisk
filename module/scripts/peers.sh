#!/system/bin/sh
# Auto-discover public EasyTier relay nodes, probe them locally and keep the
# fastest working relays in config.toml.
#
#   peers.sh refresh   fetch list, probe, select and apply (default)
#   peers.sh status    show schedule and last selection
#
# Tunables (environment):
#   AUTO_PEERS_INTERVAL       seconds between successful refreshes (default 3600)
#   AUTO_PEERS_RETRY          seconds before retry after a failed refresh (default 600)
#   AUTO_PEERS_MAX            number of peers written to config.toml (default 4)
#   AUTO_PEERS_BATCH          parallel probe cores (default 3)
#   AUTO_PEERS_PROBE_TIMEOUT  seconds to wait for a probe handshake (default 5)
#   AUTO_PEERS_URL            status page URL
set -u
umask 077

MODDIR=${MODDIR:-/data/adb/modules/easytier_minis}
export MODDIR
base=/data/adb/easytier-minis
state=$base/auto-peers
logfile=$base/logs/ops.log
config=$base/config.toml
core=$MODDIR/bin/easytier-core
cli=$MODDIR/bin/easytier-cli
ctl=$MODDIR/scripts/control.sh
lockfile=$base/auto-peers.lock

status_url=${AUTO_PEERS_URL:-https://info.qtet.cn/uptime/status/easytier}
interval=${AUTO_PEERS_INTERVAL:-3600}
retry=${AUTO_PEERS_RETRY:-600}
max_peers=${AUTO_PEERS_MAX:-4}
probe_timeout=${AUTO_PEERS_PROBE_TIMEOUT:-5}
batch=${AUTO_PEERS_BATCH:-3}

mkdir -p "$state/logs" "$base/logs"
chmod 700 "$state" "$state/logs" "$base/logs" 2>/dev/null || true

log() {
    printf '%s auto-peers: %s\n' "$(date '+%F %T')" "$*" >>"$logfile"
    lines=$(wc -l <"$logfile" 2>/dev/null || echo 0)
    if [ "${lines:-0}" -gt 800 ]; then
        tail -n 500 "$logfile" >"$logfile.tmp" && mv "$logfile.tmp" "$logfile"
    fi
}

# All configured peer URLs, one per line.
peer_uris() {
    sed -n 's/^[[:space:]]*uri[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$config" 2>/dev/null
}

# Resolve with Android's resolver: the core's own DNS often fails on these
# domains while Android's resolver works.
resolve_host() {
    host=$1
    case "$host" in
        [0-9]*.[0-9]*.[0-9]*.[0-9]*) printf '%s\n' "$host"; return 0 ;;
    esac
    address=$(/system/bin/timeout 4 ping -n -c 1 -W 1 "$host" 2>/dev/null |
        sed -n '1s/^PING [^ ]* (\([0-9.]*\)).*/\1/p')
    [ -n "$address" ] || return 1
    printf '%s\n' "$address"
}

fetch_candidates() {
    tmp=$state/status.html
    fetched=0
    i=0
    while [ $i -lt 2 ]; do
        i=$((i + 1))
        if /system/bin/curl -fsSL --connect-timeout 8 --max-time 20 \
            -A 'easytier-minis-auto-peers/1.0' \
            "$status_url?ts=$(date +%s)" -o "$tmp.$$" 2>/dev/null && [ -s "$tmp.$$" ]; then
            fetched=1
            break
        fi
        sleep 1
    done
    out=$state/candidates.raw
    : >"$out"
    if [ "$fetched" -eq 1 ]; then
        mv "$tmp.$$" "$tmp"
        chmod 600 "$tmp"
        # Node names look like: 'name':'...tcp:\/\/host:port...（... \u53EF\u4E2D\u8F6C）'
        grep -oE "'name':'[^']+'" "$tmp" 2>/dev/null | while IFS= read -r name; do
            uri=$(printf '%s' "$name" | tr -d '\\' |
                grep -oE '(tcp|udp)://[A-Za-z0-9._-]+:[0-9]{1,5}' | head -n 1)
            [ -n "$uri" ] || continue
            relay=1
            if printf '%s' "$name" | grep -Eqi '(u7981.*u4E2D.*u8F6C|禁中转)'; then
                relay=0
            fi
            printf '%s|%s\n' "$uri" "$relay"
        done | sort -u >"$out"
        rm -f "$tmp.$$"
    fi
    if [ ! -s "$out" ]; then
        rm -f "$tmp.$$"
        # Keep probing the peers already in config if the page is unreachable.
        peer_uris | while IFS= read -r uri; do
            [ -n "$uri" ] && printf '%s|1\n' "$uri"
        done >"$out"
        log "status page unavailable; probing $(wc -l <"$out" | tr -d ' ') configured peers"
    else
        log "fetched $(wc -l <"$out" | tr -d ' ') public peers"
    fi
}

build_resolved() {
    raw=$state/resolved.raw
    out=$state/resolved.list
    : >"$raw"
    while IFS='|' read -r uri relay; do
        [ -n "$uri" ] || continue
        scheme=${uri%%://*}
        hostport=${uri#*://}
        host=${hostport%:*}
        port=${hostport##*:}
        case "$port" in ''|*[!0-9]*) continue ;; esac
        ip=$(resolve_host "$host") || { log "resolve failed: $host"; continue; }
        printf '%s|%s|%s://%s:%s\n' "$uri" "$relay" "$scheme" "$ip" "$port"
    done <"$state/candidates.raw" >"$raw"
    # Deduplicate by resolved endpoint, preferring relay-capable entries.
    awk -F'|' '
        {
            key = $3
            r = $2 + 0
            if (!(key in best)) { order[++n] = key; best[key] = r; line[key] = $0 }
            else if (r == 1 && best[key] == 0) { best[key] = 1; line[key] = $0 }
        }
        END { for (i = 1; i <= n; i++) print line[order[i]] }
    ' "$raw" >"$out"
    rm -f "$raw"
    log "resolved $(wc -l <"$out" | tr -d ' ') unique endpoints"
}

probe_peer() {
    idx=$1
    uri=$2
    relay=$3
    puri=$4
    scheme=${puri%%://*}
    hostport=${puri#*://}
    port=${hostport##*:}
    rpc=$((15950 + idx))
    cfg=$state/probe.$idx.toml
    probe_log=$state/logs/probe.$idx.log
    res=$state/logs/probe.$idx.res
    rm -f "$res"
    cat >"$cfg" <<EOF
hostname = "probe"
instance_name = "probe"
ipv4 = "10.255.255.1/24"
dhcp = false
listeners = []
mapped_listeners = []
exit_nodes = []
proxy_network = []
routes = []
port_forward = []

[network_identity]
network_name = "probe-$$-$idx"
network_secret = ""

[[peer]]
uri = "$puri"

[flags]
dev_name = "etp$idx"
enable_encryption = true
enable_ipv6 = true
no_tun = true
use_smoltcp = false
enable_exit_node = false
accept_dns = false
disable_upnp = true
proxy_forward_by_system = false
enable_udp_broadcast_relay = false

[file_logger]
level = "off"

[console_logger]
level = "off"
EOF
    "$core" --disable-env-parsing --rpc-portal 127.0.0.1:$rpc \
        -c "$cfg" --console-log-level info >"$probe_log" 2>&1 &
    cpid=$!
    ok=0
    tries=0
    limit=$((probe_timeout * 4))
    while [ $tries -lt $limit ]; do
        # The core logs the handshake result; polling the log is much cheaper
        # than spawning easytier-cli every 200ms.
        if grep -q 'new peer added' "$probe_log" 2>/dev/null; then
            ok=1
            break
        fi
        kill -0 "$cpid" 2>/dev/null || break
        sleep 0.25
        tries=$((tries + 1))
    done
    if [ "$ok" -eq 1 ]; then
        # Require the link to stay up and carry traffic (some relays accept TCP
        # but drop the tunnel right after the handshake).
        sleep 2
        if /system/bin/timeout 2 "$cli" --rpc-portal 127.0.0.1:$rpc \
            connector list 2>/dev/null | grep -q 'status: Connected'; then
            pline=$(/system/bin/timeout 3 "$cli" --rpc-portal 127.0.0.1:$rpc \
                peer 2>/dev/null | grep 'PublicServer' | head -n 1)
            if [ -n "$pline" ]; then
                lat=$(printf '%s\n' "$pline" |
                    awk -F'|' '{gsub(/[ \t\r]/,"",$5); print $5}')
                loss=$(printf '%s\n' "$pline" |
                    awk -F'|' '{gsub(/[ \t\r%]/,"",$6); print $6}')
                case "$lat" in ''|*[!0-9.]*) lat= ;; esac
                case "$loss" in ''|*[!0-9.]*) loss= ;; esac
                if [ -n "$lat" ] && [ -n "$loss" ] &&
                    awk -v l="$lat" -v o="$loss" \
                        'BEGIN { exit !((l + 0) > 0 && (o + 0) < 100) }'; then
                    printf '%s|%s|%s|%s|%s\n' \
                        "$lat" "$relay" "$scheme" "$uri" "$puri" >"$res"
                fi
            fi
        fi
    fi
    kill "$cpid" 2>/dev/null
    sleep 0.2
    kill -9 "$cpid" 2>/dev/null
    wait "$cpid" 2>/dev/null
    rm -f "$cfg" "$probe_log"
}

probe_all() {
    # Clean leftovers from a previous interrupted run.
    pkill -f "$state/probe\." 2>/dev/null || true
    rm -f "$state"/probe.*.toml "$state"/logs/probe.*
    idx=0
    running=0
    while IFS='|' read -r uri relay puri; do
        [ -n "$uri" ] || continue
        idx=$((idx + 1))
        probe_peer "$idx" "$uri" "$relay" "$puri" &
        running=$((running + 1))
        if [ "$running" -ge "$batch" ]; then
            wait
            running=0
        fi
    done <"$state/resolved.list"
    [ "$running" -gt 0 ] && wait
    cat "$state"/logs/probe.*.res 2>/dev/null |
        sort -t'|' -k1,1n >"$state/results.txt"
    rm -f "$state"/logs/probe.*.res
    log "probe done: $(wc -l <"$state/results.txt" | tr -d ' ') reachable of $idx"
}

select_peers() {
    # Fill every slot with relay-capable nodes first (sorted by measured
    # latency); use non-relay nodes only as extra fallback slots.
    awk -F'|' -v max="$max_peers" '
        { line[NR] = $0; relay[NR] = $2 + 0 }
        END {
            chosen = 0
            for (i = 1; i <= NR && chosen < max; i++)
                if (relay[i] == 1) { print line[i]; sel[i] = 1; chosen++ }
            for (i = 1; i <= NR && chosen < max; i++)
                if (!sel[i]) { print line[i]; sel[i] = 1; chosen++ }
        }
    ' "$state/results.txt" >"$state/selected.raw"
}

apply_selection() {
    sum=$state/last-result.txt
    : >"$state/selected.uris"
    while IFS='|' read -r lat relay scheme uri puri; do
        [ -n "$uri" ] || continue
        printf '%s\n' "$uri" >>"$state/selected.uris"
    done <"$state/selected.raw"
    {
        printf '# %s\n' "$(date '+%F %T')"
        awk -F'|' '{ printf "%6.2f ms  relay=%s  %s\n", $1, $2, $4 }' \
            "$state/selected.raw"
    } >"$sum"

    [ -s "$state/selected.uris" ] || return 1
    peer_uris >"$state/current.uris"
    changed=0
    if ! cmp -s "$state/current.uris" "$state/selected.uris"; then
        changed=1
        block=$state/peers.block
        : >"$block"
        while IFS= read -r uri; do
            [ -n "$uri" ] || continue
            printf '[[peer]]\nuri = "%s"\n\n' "$uri" >>"$block"
        done <"$state/selected.uris"
        tmp=$base/.config.auto.$$
        awk -v pf="$block" '
            BEGIN {
                while ((getline l < pf) > 0) peers = peers l "\n"
                inserted = 0
                skip = 0
            }
            {
                if ($0 ~ /^[[:space:]]*\[\[peer\]\][[:space:]]*$/) { skip = 1; next }
                if (skip && $0 ~ /^[[:space:]]*\[/) { skip = 0 }
                if (skip) next
                if (!inserted && $0 ~ /^[[:space:]]*\[flags\]/) {
                    printf "%s", peers
                    inserted = 1
                }
                print
            }
            END {
                if (!inserted) printf "\n%s", peers
            }
        ' "$config" >"$tmp"
        if ! "$core" --disable-env-parsing -c "$tmp" --check-config >/dev/null 2>&1; then
            log "generated config rejected by core; keeping current peers"
            rm -f "$tmp" "$block"
            return 1
        fi
        chmod 600 "$tmp"
        cp -p "$config" "$state/config.prev" 2>/dev/null || true
        mv "$tmp" "$config"
        chmod 600 "$config"
        rm -f "$block"
        log "config peers updated ($(wc -l <"$state/selected.uris" | tr -d ' ') nodes)"
    else
        log "selected peers unchanged"
    fi

    # Sync runtime connectors without dropping the tunnel.
    if [ -n "$(/system/bin/sh "$ctl" status 2>/dev/null || true)" ]; then
        /system/bin/sh "$ctl" follow >/dev/null 2>&1 || true
    fi
    return 0
}

schedule() {
    printf '%s\n' "$1" >"$state/next-run"
}

do_refresh() {
    exec 9>"$lockfile"
    if ! flock -n 9 9>&9; then
        log "refresh already running; skipped"
        return 0
    fi
    started=$(date +%s)
    fetch_candidates
    build_resolved
    if [ ! -s "$state/resolved.list" ]; then
        log "no resolvable public peer; keeping existing peers"
        schedule $(( $(date +%s) + retry ))
        return 0
    fi
    probe_all
    if [ ! -s "$state/results.txt" ]; then
        log "no reachable public peer; keeping existing peers"
        schedule $(( $(date +%s) + retry ))
        return 0
    fi
    select_peers
    if ! apply_selection; then
        schedule $(( $(date +%s) + retry ))
        return 0
    fi
    now=$(date +%s)
    printf '%s\n' "$now" >"$state/last-run"
    schedule $((now + interval))
    log "refresh finished in $((now - started))s; next in ${interval}s"
}

show_status() {
    printf 'next-run: %s\n' "$(cat "$state/next-run" 2>/dev/null || echo unknown)"
    printf 'last-run: %s\n' "$(cat "$state/last-run" 2>/dev/null || echo unknown)"
    printf 'configured peers:\n'
    peer_uris | sed 's/^/  /'
    if [ -f "$state/last-result.txt" ]; then
        printf 'last selection:\n'
        sed 's/^/  /' "$state/last-result.txt"
    fi
    if [ -s "$state/results.txt" ]; then
        printf 'last probe results (reachable):\n'
        awk -F'|' '{ printf "  %6.2f ms  relay=%s  %s -> %s\n", $1, $2, $4, $5 }' \
            "$state/results.txt"
    fi
}

case "${1:-refresh}" in
    refresh) do_refresh ;;
    status) show_status ;;
    *)
        echo "usage: $0 refresh|status" >&2
        exit 2
        ;;
esac
