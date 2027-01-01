#!/system/bin/sh
# Auto-discover public EasyTier relay nodes, probe them locally and keep the
# fastest working relays in config.toml.
#
# [[peer]] blocks outside the managed markers below are user-fixed peers and
# are never modified by this script; only the block between
#   # >>> auto-peers >>>
#   # <<< auto-peers <<<
# is rewritten.
#
#   peers.sh refresh   fetch list, probe, select and apply
#   peers.sh check     scheduled gate: refresh only when relays look unhealthy
#   peers.sh apply     re-select from the last probe results and apply
#   peers.sh migrate   move existing peers into fixed + managed blocks
#   peers.sh status    show schedule and last selection
#
# Tunables (environment):
#   AUTO_PEERS_INTERVAL       seconds between successful refreshes (default 3600)
#   AUTO_PEERS_RETRY          seconds before retry after a failed refresh (default 600)
#   AUTO_PEERS_MAX            maximum auto peers kept in config.toml (default 4)
#   AUTO_PEERS_MIN            relay count below which a retry is scheduled sooner (default 2)
#   AUTO_PEERS_BATCH          parallel probe cores (default 3)
#   AUTO_PEERS_PROBE_TIMEOUT  seconds to wait for one probe handshake (default 8)
#   AUTO_PEERS_PROBE_ATTEMPTS probe attempts per node (default 2)
#   AUTO_PEERS_MAX_AGE        seconds before an idle refresh is forced (default 86400)
#   AUTO_PEERS_HYSTERESIS     kept peers are scored at this percent of latency (default 70)
#   AUTO_PEERS_VERIFY_WAIT    seconds to wait for required peers after apply (default 15)
#   AUTO_PEERS_URL            status page URL
set -u
umask 077

MODDIR=${MODDIR:-/data/adb/modules/easytier_minis}
export MODDIR
base=${EASYTIER_BASE:-/data/adb/easytier-minis}
state=$base/auto-peers
logfile=$base/logs/ops.log
config=$base/config.toml
core=${EASYTIER_CORE:-$MODDIR/bin/easytier-core}
cli=${EASYTIER_CLI:-$MODDIR/bin/easytier-cli}
ctl=${EASYTIER_CTL:-$MODDIR/scripts/control.sh}
lockfile=$base/auto-peers.lock
required_file=$state/required-peers

status_url=${AUTO_PEERS_URL:-https://info.qtet.cn/uptime/status/easytier}
interval=${AUTO_PEERS_INTERVAL:-3600}
retry=${AUTO_PEERS_RETRY:-600}
max_peers=${AUTO_PEERS_MAX:-4}
min_peers=${AUTO_PEERS_MIN:-2}
probe_timeout=${AUTO_PEERS_PROBE_TIMEOUT:-8}
probe_attempts=${AUTO_PEERS_PROBE_ATTEMPTS:-2}
batch=${AUTO_PEERS_BATCH:-3}
max_age=${AUTO_PEERS_MAX_AGE:-86400}
hysteresis=${AUTO_PEERS_HYSTERESIS:-70}
verify_wait=${AUTO_PEERS_VERIFY_WAIT:-15}

mkdir -p "$state/logs" "$base/logs"
chmod 700 "$state" "$state/logs" "$base/logs" 2>/dev/null || true

log() {
    printf '%s auto-peers: %s\n' "$(date '+%F %T')" "$*" >>"$logfile"
    lines=$(wc -l <"$logfile" 2>/dev/null || echo 0)
    if [ "${lines:-0}" -gt 800 ]; then
        tail -n 500 "$logfile" >"$logfile.tmp" && mv "$logfile.tmp" "$logfile"
    fi
}

# All configured peer URLs (fixed + auto), one per line.
all_uris() {
    sed -n 's/^[[:space:]]*uri[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$config" 2>/dev/null
}

# Fixed peers: [[peer]] entries outside the managed block.
fixed_uris() {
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
    ' "$config" 2>/dev/null
}

# Automatic peers: [[peer]] entries inside the managed block.
auto_uris() {
    awk '
        /^[[:space:]]*# >>> auto-peers >>>/ { auto = 1; next }
        /^[[:space:]]*# <<< auto-peers <<</ { auto = 0; next }
        !auto { next }
        /^[[:space:]]*uri[[:space:]]*=[[:space:]]*"/ {
            line = $0
            sub(/^[^"]*"/, "", line)
            sub(/".*$/, "", line)
            if (line != "") print line
        }
    ' "$config" 2>/dev/null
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

# Keep the last few configurations so a bad refresh can always be undone.
backup_config() {
    [ -f "$config" ] || return 0
    mkdir -p "$state/history"
    chmod 700 "$state/history" 2>/dev/null || true
    cp -p "$config" "$state/history/config-$(date '+%Y%m%d-%H%M%S').toml" 2>/dev/null || true
    ls -1t "$state/history"/config-*.toml 2>/dev/null | sed -n '6,$p' | while IFS= read -r old; do
        [ -n "$old" ] && rm -f "$old"
    done
}

# Required peers (one hostname or IPv4 per line) must stay visible after a
# refresh; see verify_after_apply.
required_ok() {
    [ -s "$required_file" ] || return 0
    data=$("$cli" -o json peer 2>/dev/null | tr -d '\r' | tr '\n' ' ')
    [ -n "$data" ] || return 1
    while IFS= read -r name; do
        case "$name" in ''|'#'*) continue ;; esac
        printf '%s\n' "$data" | grep -Fq "\"hostname\": \"$name\"" && continue
        printf '%s\n' "$data" | grep -Fq "\"ipv4\": \"$name\"" && continue
        return 1
    done <"$required_file"
    return 0
}

sync_follow() {
    if [ -n "$(/system/bin/sh "$ctl" status 2>/dev/null || true)" ]; then
        /system/bin/sh "$ctl" follow >/dev/null 2>&1 || true
    fi
}

# Pre-marker configs: every existing [[peer]] becomes a fixed peer, and peers
# that an earlier refresh removed are recovered from config.prev. Runs once.
do_migrate() {
    [ -f "$config" ] || return 0
    if grep -q '^# >>> auto-peers >>>' "$config" 2>/dev/null; then
        return 0
    fi
    fixed=$state/fixed.list
    {
        all_uris
        if [ -f "$state/config.prev" ]; then
            sed -n 's/^[[:space:]]*uri[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$state/config.prev" 2>/dev/null
        fi
    } | awk 'NF && !seen[$0]++' >"$fixed"
    count=$(grep -c . "$fixed" 2>/dev/null || true)
    case "$count" in ''|*[!0-9]*) count=0 ;; esac
    tmp=$base/.config.migrate.$$
    awk -v fl="$fixed" '
        BEGIN {
            while ((getline u < fl) > 0) {
                if (u == "") continue
                add = add "[[peer]]\nuri = \"" u "\"\n\n"
            }
            add = add "# >>> auto-peers >>>\n# <<< auto-peers <<<\n\n"
            inserted = 0
            skip = 0
        }
        /^[[:space:]]*\[\[peer\]\][[:space:]]*$/ { skip = 1; next }
        skip && /^[[:space:]]*\[/ { skip = 0 }
        skip { next }
        !inserted && /^[[:space:]]*\[flags\]/ { printf "%s", add; inserted = 1 }
        { print }
        END { if (!inserted) printf "\n%s", add }
    ' "$config" >"$tmp"
    if [ ! -s "$tmp" ] || ! "$core" --disable-env-parsing -c "$tmp" --check-config >/dev/null 2>&1; then
        log "migration: core rejected migrated config; keeping it unchanged"
        rm -f "$tmp" "$fixed"
        return 1
    fi
    chmod 600 "$tmp"
    backup_config
    mv "$tmp" "$config"
    chmod 600 "$config"
    rm -f "$fixed"
    log "migrated config: ${count} fixed peer(s), managed block added"
    return 0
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
    if [ "$fetched" -ne 1 ]; then
        rm -f "$tmp.$$"
        log "status page unavailable; keeping existing peers"
        return 1
    fi
    mv "$tmp.$$" "$tmp"
    chmod 600 "$tmp"
    out=$state/candidates.raw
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
    # Keep probing the relays currently in use so a still-good node is never
    # dropped just because the status page reshuffled its list.
    if [ -s "$out" ]; then
        auto_uris | while IFS= read -r uri; do
            [ -n "$uri" ] || continue
            grep -Fq "$uri|" "$out" || printf '%s|1\n' "$uri"
        done >>"$out"
    fi
    if [ ! -s "$out" ]; then
        log "status page returned no usable peer; keeping existing peers"
        return 1
    fi
    log "fetched $(wc -l <"$out" | tr -d ' ') candidates"
    return 0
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
    attempt=1
    while [ "$attempt" -le "$probe_attempts" ]; do
        : >"$probe_log"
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
            # Require the link to stay up and carry traffic (some relays accept
            # TCP but drop the tunnel right after the handshake).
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
        if [ -s "$res" ]; then
            break
        fi
        attempt=$((attempt + 1))
        sleep 0.4
    done
    if [ ! -s "$res" ]; then
        # Keep the failed probe log (one per slot) so slow or picky relays can
        # be diagnosed later.
        mv "$probe_log" "$state/logs/failed.$idx.log" 2>/dev/null || rm -f "$probe_log"
    fi
    rm -f "$cfg" "$probe_log"
}

probe_all() {
    # Clean leftovers from a previous interrupted run.
    pkill -f "$state/probe\." 2>/dev/null || true
    rm -f "$state"/probe.*.toml "$state"/logs/probe.* "$state"/logs/failed.*.log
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
    # Fill every slot with relay-capable nodes first, then fallen-back
    # non-relay nodes. Previously selected peers are scored at a fraction of
    # their measured latency so small fluctuation does not swap working relays.
    auto_uris >"$state/prev.uris"
    awk -F'|' -v max="$max_peers" -v hyst="$hysteresis" -v pf="$state/prev.uris" '
        BEGIN {
            while ((getline u < pf) > 0) prev[u] = 1
            close(pf)
        }
        {
            m++
            line[m] = $0
            relay[m] = $2 + 0
            lat = $1 + 0
            sc[m] = ($4 in prev) ? lat * hyst / 100 : lat
        }
        END {
            chosen = 0
            for (pass = 1; pass <= 2; pass++) {
                want = (pass == 1) ? 1 : 0
                while (chosen < max) {
                    best = 0
                    for (j = 1; j <= m; j++) {
                        if (used[j] || relay[j] != want) continue
                        if (best == 0 || sc[j] < sc[best]) best = j
                    }
                    if (best == 0) break
                    used[best] = 1
                    print line[best]
                    chosen++
                }
            }
        }
    ' "$state/results.txt" >"$state/selected.raw"
}

# Wait for required peers after connectors changed; restore config.prev when
# they disappear.
verify_after_apply() {
    [ -s "$required_file" ] || return 0
    [ -n "$(/system/bin/sh "$ctl" status 2>/dev/null || true)" ] || return 0
    if ! required_ok; then
        log "required peer offline before refresh; skipping post-apply check"
        return 0
    fi
    if required_ok; then
        log "required peer online after refresh"
        return 0
    fi
    i=0
    while [ "$i" -lt "$verify_wait" ]; do
        sleep 1
        i=$((i + 1))
        if required_ok; then
            log "required peer online after refresh (${i}s)"
            return 0
        fi
    done
    log "required peer lost after refresh; rolling back previous peers"
    if [ -f "$state/config.prev" ]; then
        if cp -p "$state/config.prev" "$config.rb.$$" 2>/dev/null &&
            mv "$config.rb.$$" "$config" && chmod 600 "$config"; then
            sync_follow
            sleep 2
            if required_ok; then
                log "rollback restored required peer"
            else
                log "rollback done but required peer still offline"
            fi
        fi
    fi
    return 2
}

apply_selection() {
    sum=$state/last-result.txt
    fixed_uris >"$state/fixed.uris"
    : >"$state/selected.uris"
    printf '# %s\n' "$(date '+%F %T')" >"$sum"
    while IFS='|' read -r lat relay scheme uri puri; do
        [ -n "$uri" ] || continue
        if grep -Fxq "$uri" "$state/fixed.uris" 2>/dev/null; then
            printf '%6.2f ms  relay=%s  %s  (fixed, skipped)\n' \
                "$lat" "$relay" "$uri" >>"$sum"
            continue
        fi
        printf '%s\n' "$uri" >>"$state/selected.uris"
        printf '%6.2f ms  relay=%s  %s\n' "$lat" "$relay" "$uri" >>"$sum"
    done <"$state/selected.raw"

    auto_uris >"$state/current.uris"
    if cmp -s "$state/current.uris" "$state/selected.uris"; then
        log "selected peers unchanged"
        sync_follow
        return 0
    fi

    block=$state/peers.block
    {
        printf '# >>> auto-peers >>>\n'
        printf '# 本段由 peers.sh 自动优选维护，手动节点请写到本段上方的 [[peer]]\n'
        while IFS= read -r uri; do
            [ -n "$uri" ] || continue
            printf '[[peer]]\nuri = "%s"\n\n' "$uri"
        done <"$state/selected.uris"
        printf '# <<< auto-peers <<<\n\n'
    } >"$block"
    tmp=$base/.config.auto.$$
    # Drop the old managed block wherever it is and insert the new one right
    # before [flags]. Fixed [[peer]] entries are left untouched.
    awk -v blk="$block" '
        BEGIN {
            while ((getline l < blk) > 0) block = block l "\n"
            close(blk)
            inserted = 0
            skip = 0
        }
        /^[[:space:]]*# >>> auto-peers >>>/ { skip = 1; next }
        /^[[:space:]]*# <<< auto-peers <<</ { skip = 0; next }
        skip { next }
        !inserted && /^[[:space:]]*\[flags\]/ { printf "%s", block; inserted = 1 }
        { print }
        END { if (!inserted) printf "\n%s", block }
    ' "$config" >"$tmp"
    if ! "$core" --disable-env-parsing -c "$tmp" --check-config >/dev/null 2>&1; then
        log "generated config rejected by core; keeping current peers"
        rm -f "$tmp" "$block"
        return 1
    fi
    chmod 600 "$tmp"
    cp -p "$config" "$state/config.prev" 2>/dev/null || true
    backup_config
    mv "$tmp" "$config"
    chmod 600 "$config"
    rm -f "$block"
    log "config auto peers updated ($(wc -l <"$state/selected.uris" | tr -d ' ') nodes)"

    # Sync runtime connectors without dropping the tunnel.
    sync_follow
    verify_after_apply
    [ $? -eq 2 ] && return 2
    return 0
}

schedule() {
    printf '%s\n' "$1" >"$state/next-run"
}

# A scheduled run only probes when something actually looks wrong.
needs_refresh() {
    now=$(date +%s)
    last=$(cat "$state/last-probe" 2>/dev/null || echo 0)
    case "$last" in ''|*[!0-9]*) last=0 ;; esac
    if [ $((now - last)) -ge "$max_age" ]; then
        return 0
    fi
    if [ -s "$required_file" ] && ! required_ok; then
        return 0
    fi
    auto=$(auto_uris)
    [ -n "$auto" ] || return 1
    conn=$("$cli" connector list 2>/dev/null | awk '
        /url: "/ {
            line = $0
            sub(/^[^"]*"/, "", line)
            sub(/".*$/, "", line)
            url = line
        }
        /status: / {
            st = $0
            sub(/^[^:]*: */, "", st)
            sub(/,.*/, "", st)
            if (url != "") print url " " st
            url = ""
        }
    ')
    [ -n "$conn" ] || return 0
    for uri in $auto; do
        scheme=${uri%%://*}
        hostport=${uri#*://}
        host=${hostport%:*}
        port=${hostport##*:}
        if printf '%s\n' "$conn" | grep -Fxq "$uri Connected"; then
            continue
        fi
        ip=$(resolve_host "$host" 2>/dev/null || true)
        if [ -n "$ip" ] && printf '%s\n' "$conn" | grep -Fxq "$scheme://$ip:$port Connected"; then
            continue
        fi
        return 0
    done
    return 1
}

do_refresh() {
    exec 9>"$lockfile"
    if ! flock -n 9 9>&9; then
        log "refresh already running; skipped"
        return 0
    fi
    started=$(date +%s)
    if ! do_migrate; then
        schedule $(( $(date +%s) + retry ))
        return 0
    fi
    if ! fetch_candidates; then
        schedule $(( $(date +%s) + retry ))
        return 0
    fi
    build_resolved
    if [ ! -s "$state/resolved.list" ]; then
        log "no resolvable public peer; keeping existing peers"
        schedule $(( $(date +%s) + retry ))
        return 0
    fi
    date +%s >"$state/last-probe"
    probe_all
    if [ ! -s "$state/results.txt" ]; then
        log "no reachable public peer; keeping existing peers"
        schedule $(( $(date +%s) + retry ))
        return 0
    fi
    select_peers
    apply_selection
    rc=$?
    now=$(date +%s)
    printf '%s\n' "$now" >"$state/last-run"
    count=$(auto_uris | grep -c . 2>/dev/null || true)
    if [ "$rc" -eq 1 ]; then
        schedule $(( now + retry ))
        log "refresh failed; retry in ${retry}s"
        return 0
    fi
    if [ "$rc" -eq 2 ]; then
        schedule $(( now + retry ))
        log "refresh rolled back; retry in ${retry}s"
        return 0
    fi
    if [ "${count:-0}" -lt "$min_peers" ]; then
        schedule $(( now + retry ))
        log "refresh finished in $((now - started))s; only ${count:-0} auto peer(s), retry in ${retry}s"
        return 0
    fi
    schedule $(( now + interval ))
    log "refresh finished in $((now - started))s; next in ${interval}s"
}

do_check() {
    exec 9>"$lockfile"
    if ! flock -n 9 9>&9; then
        log "refresh already running; skipped"
        return 0
    fi
    flock -u 9 9>&9
    if needs_refresh; then
        do_refresh
    else
        now=$(date +%s)
        schedule $(( now + interval ))
        log "scheduled probe skipped: relays healthy; next in ${interval}s"
    fi
}

show_status() {
    printf 'next-run: %s\n' "$(cat "$state/next-run" 2>/dev/null || echo unknown)"
    printf 'last-run: %s\n' "$(cat "$state/last-run" 2>/dev/null || echo unknown)"
    printf 'fixed peers:\n'
    fixed_uris | sed 's/^/  /'
    printf 'auto peers:\n'
    auto_uris | sed 's/^/  /'
    if [ -s "$required_file" ]; then
        printf 'required peers:\n'
        sed 's/^/  /' "$required_file"
    fi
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
    check) do_check ;;
    migrate) do_migrate ;;
    apply)
        do_migrate || exit 1
        if [ ! -s "$state/results.txt" ]; then
            echo "no probe results" >&2
            exit 1
        fi
        select_peers
        apply_selection
        ;;
    status) show_status ;;
    *)
        echo "usage: $0 refresh|check|apply|migrate|status" >&2
        exit 2
        ;;
esac
