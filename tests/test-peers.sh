#!/bin/sh
# Offline regression tests for peers.sh / apply-config.sh / status.sh.
#
# They run on a desktop shell with no EasyTier core and no network: the core,
# cli and control scripts are replaced by stubs, and the config fixtures mimic
# a config.toml with fixed peers plus the managed auto-peers block.
#
#   sh tests/test-peers.sh
set -u
TZ=${TZ:-UTC}
export TZ

HERE=$(cd "$(dirname "$0")" && pwd)
MODSRC=$HERE/../module/scripts
WORK=${TMPDIR:-/tmp}/easytier-peers-test.$$
mkdir -p "$WORK"
trap 'rm -rf "$WORK"' EXIT

# Busybox applets (awk, cmp, flock, ...) are required; the suite expects them
# on PATH when the host does not ship coreutils (e.g. a Debian chroot).
if ! command -v awk >/dev/null 2>&1; then
    echo "awk not found on PATH" >&2
    exit 1
fi

PASS=0
FAIL=0
CASE_NO=0

ok() { PASS=$((PASS + 1)); printf 'ok   - %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL - %s\n' "$1"; }
check() { # check <description> <command...>
    desc=$1
    shift
    if "$@"; then ok "$desc"; else bad "$desc"; fi
}
contains() { grep -Fq "$1" "$2"; }
not_contains() { ! grep -Fq "$1" "$2"; }

# Fresh sandbox for one case.
new_case() {
    CASE_NO=$((CASE_NO + 1))
    CASE=$WORK/case$CASE_NO
    base=$CASE/state
    mod=$CASE/mod
    mkdir -p "$base/auto-peers/logs" "$base/logs" "$mod/scripts" "$mod/bin" "$base/fake"
    cp "$MODSRC/peers.sh" "$MODSRC/apply-config.sh" "$MODSRC/status.sh" "$mod/scripts/"
    cp "$MODSRC/../module.prop" "$mod/module.prop" 2>/dev/null || : >"$mod/module.prop"
    : >"$base/fake/peers.json"
    : >"$base/fake/connectors.txt"
    : >"$base/fake/touch"

    cat >"$mod/bin/easytier-core" <<'EOF'
#!/system/bin/sh
# Test stub: only --check-config matters; reject configs containing REJECT.
cfg=
while [ $# -gt 0 ]; do
    case "$1" in
        -c) cfg=$2; shift 2 ;;
        *) shift ;;
    esac
done
for a in "$@"; do :; done
case "$*" in *--check-config*)
    [ -n "$cfg" ] || exit 1
    grep -q 'REJECT' "$cfg" 2>/dev/null && exit 1
    exit 0
    ;;
esac
exit 0
EOF
    cat >"$mod/bin/easytier-cli" <<'EOF'
#!/system/bin/sh
# Test stub: prints the peer JSON / connector list fixtures. With
# FAKE_PEER_ONCE set, the required peer TIANXUAN2 is only reported for the
# first invocation (so the post-apply check can be exercised).
dir=$EASYTIER_BASE/fake
case " $* " in
    *" peer "*)
        n=$(cat "$dir/touch" 2>/dev/null || echo 0)
        n=$((n + 1))
        printf '%s\n' "$n" >"$dir/touch"
        if [ -n "${FAKE_PEER_ONCE:-}" ]; then
            if [ "$n" -le 1 ]; then
                printf '%s\n' '{"hostname": "TIANXUAN2", "ipv4": "10.173.243.1"}'
            else
                printf '%s\n' '{"hostname": "PublicServer_x"}'
            fi
        else
            cat "$dir/peers.json" 2>/dev/null
        fi
        ;;
    *" connector list "*)
        cat "$dir/connectors.txt" 2>/dev/null
        ;;
    *)
        cat "$dir/connectors.txt" 2>/dev/null
        ;;
esac
exit 0
EOF
    cat >"$mod/scripts/control.sh" <<'EOF'
#!/system/bin/sh
case "${1:-status}" in
    status)
        [ -e "$EASYTIER_BASE/fake/running" ] && echo 12345
        ;;
    follow)
        printf 'follow\n' >>"$EASYTIER_BASE/fake/control.log"
        ;;
esac
exit 0
EOF
    chmod 755 "$mod/bin/easytier-core" "$mod/bin/easytier-cli" "$mod/scripts/control.sh"
    touch "$base/fake/running"
}

run_peers() { # run_peers <args...>  (env overrides are inherited)
    MODDIR=$mod EASYTIER_BASE=$base \
        EASYTIER_CORE=$mod/bin/easytier-core EASYTIER_CLI=$mod/bin/easytier-cli \
        EASYTIER_CTL=$mod/scripts/control.sh \
        /system/bin/sh "$mod/scripts/peers.sh" "$@"
}

write_config() { # write_config <file> ; stdin = content
    umask 077
    cat >"$1"
}

# ---------------------------------------------------------------------------
# 1. Migration keeps old peers as fixed nodes and adds the managed block.
new_case
write_config "$base/config.toml" <<'EOF'
hostname = "android-home"
ipv4 = "10.173.243.2/24"

[network_identity]
network_name = "home-test"
network_secret = "x"

[[peer]]
uri = "tcp://225284.xyz:11010"

[flags]
dev_name = "et_home"
enable_encryption = true
EOF
write_config "$base/auto-peers/config.prev" <<'EOF'
hostname = "android-home"
ipv4 = "10.173.243.2/24"

[network_identity]
network_name = "home-test"
network_secret = "x"

[[peer]]
uri = "udp://183.230.36.171:11010"

[[peer]]
uri = "tcp://225284.xyz:11010"

[flags]
dev_name = "et_home"
enable_encryption = true
EOF
run_peers migrate >/dev/null 2>&1
cfg=$base/config.toml
check "migrate: marker block added" contains '# >>> auto-peers >>>' "$cfg"
check "migrate: previous config peer kept as fixed" contains 'uri = "tcp://225284.xyz:11010"' "$cfg"
check "migrate: peer from config.prev recovered" contains 'uri = "udp://183.230.36.171:11010"' "$cfg"
check "migrate: fixed peers precede the marker" \
    sh -c "[ \$(grep -n 'uri = \"udp://183.230.36.171:11010\"' '$cfg' | cut -d: -f1) -lt \$(grep -n '# >>> auto-peers >>>' '$cfg' | cut -d: -f1) ]"
check "migrate: duplicate peer listed once" \
    sh -c "[ \$(grep -c '225284.xyz' '$cfg') -eq 1 ]"
check "migrate: history snapshot written" \
    sh -c "ls '$base/auto-peers/history'/config-*.toml >/dev/null 2>&1"
run_peers migrate >/dev/null 2>&1
check "migrate: second run leaves one marker" \
    sh -c "[ \$(grep -c '# >>> auto-peers >>>' '$cfg') -eq 1 ]"

# ---------------------------------------------------------------------------
# 2. apply rewrites only the managed block and skips fixed duplicates.
printf '%s\n' \
    '12.50|1|tcp|tcp://new.example:11010|tcp://1.1.1.1:11010' \
    '20.00|1|tcp|tcp://225284.xyz:11010|tcp://5.6.7.8:11010' \
    '30.00|1|tcp|tcp://new2.example:11010|tcp://9.9.9.9:11010' \
    >"$base/auto-peers/results.txt"
: >"$base/required-none"
run_peers apply >/dev/null 2>&1
check "apply: fixed peer still present" contains 'uri = "udp://183.230.36.171:11010"' "$cfg"
check "apply: fixed peer still before marker" \
    sh -c "[ \$(grep -n 'uri = \"udp://183.230.36.171:11010\"' '$cfg' | cut -d: -f1) -lt \$(grep -n '# >>> auto-peers >>>' '$cfg' | cut -d: -f1) ]"
check "apply: new relay in managed block" \
    sh -c "awk '/# >>> auto-peers >>>/{a=1} /# <<< auto-peers <<</{a=0} a' '$cfg' | grep -Fq 'tcp://new.example:11010'"
check "apply: second new relay in managed block" contains 'tcp://new2.example:11010' "$cfg"
check "apply: fixed duplicate skipped in block" \
    sh -c "awk '/# >>> auto-peers >>>/{a=1} /# <<< auto-peers <<</{a=0} a' '$cfg' | grep -Fq '225284.xyz' && exit 1 || exit 0"
check "apply: result note mentions skipped fixed peer" contains '(fixed, skipped)' "$base/auto-peers/last-result.txt"
check "apply: follow requested" contains 'follow' "$base/fake/control.log"
check "apply: config stays 0600" sh -c "[ \$(stat -c %a '$cfg') = 600 ]"

# ---------------------------------------------------------------------------
# 3. Hysteresis keeps a still-good relay unless a new one is clearly faster.
new_case
write_config "$base/config.toml" <<'EOF'
[network_identity]
network_name = "home-test"

[[peer]]
uri = "udp://183.230.36.171:11010"

# >>> auto-peers >>>
[[peer]]
uri = "tcp://new.example:11010"

# <<< auto-peers <<<

[flags]
dev_name = "et_home"
EOF
printf '%s\n' \
    '11.00|1|tcp|tcp://new.example:11010|tcp://1.1.1.1:11010' \
    '9.00|1|tcp|tcp://fresh.example:11010|tcp://2.2.2.2:11010' \
    >"$base/auto-peers/results.txt"
AUTO_PEERS_MAX=1 run_peers apply >/dev/null 2>&1
cfg=$base/config.toml
check "hysteresis: kept relay wins over a slightly faster new one" contains 'tcp://new.example:11010' "$cfg"
check "hysteresis: fresh relay not written with MAX=1" not_contains 'fresh.example' "$cfg"

# ---------------------------------------------------------------------------
# 4. A selection that only repeats fixed peers empties the managed block.
new_case
write_config "$base/config.toml" <<'EOF'
[network_identity]
network_name = "home-test"

[[peer]]
uri = "udp://183.230.36.171:11010"

# >>> auto-peers >>>
[[peer]]
uri = "tcp://old.example:11010"

# <<< auto-peers <<<

[flags]
dev_name = "et_home"
EOF
printf '%s\n' '5.00|1|tcp|tcp://183.230.36.171:11010|tcp://183.230.36.171:11010' \
    >"$base/auto-peers/results.txt"
run_peers apply >/dev/null 2>&1
cfg=$base/config.toml
check "dedupe: old auto relay removed when selection is fixed-only" not_contains 'old.example' "$cfg"
check "dedupe: marker block still present" contains '# >>> auto-peers >>>' "$cfg"
check "dedupe: fixed peer kept" contains 'udp://183.230.36.171:11010' "$cfg"

# ---------------------------------------------------------------------------
# 5. Required peer disappearing after apply triggers rollback (rc 2).
new_case
write_config "$base/config.toml" <<'EOF'
[network_identity]
network_name = "home-test"

[[peer]]
uri = "udp://183.230.36.171:11010"

# >>> auto-peers >>>
[[peer]]
uri = "tcp://old.example:11010"

# <<< auto-peers <<<

[flags]
dev_name = "et_home"
EOF
printf '%s\n' 'TIANXUAN2' >"$base/auto-peers/required-peers"
printf '%s\n' '10.00|1|tcp|tcp://bad.example:11010|tcp://3.3.3.3:11010' \
    >"$base/auto-peers/results.txt"
AUTO_PEERS_VERIFY_WAIT=1 FAKE_PEER_ONCE=1 run_peers apply >/dev/null 2>&1
rc=$?
cfg=$base/config.toml
check "rollback: apply reports rc 2" sh -c "[ $rc -eq 2 ]"
check "rollback: previous auto relay restored" contains 'tcp://old.example:11010' "$cfg"
check "rollback: bad relay not left behind" not_contains 'bad.example' "$cfg"
check "rollback: logged" sh -c "grep -q 'rolling back previous peers' '$base/logs/ops.log'"

# 5b. Required peer already offline before apply: no rollback, no change alarm.
new_case
write_config "$base/config.toml" <<'EOF'
[network_identity]
network_name = "home-test"

[[peer]]
uri = "udp://183.230.36.171:11010"

# >>> auto-peers >>>
[[peer]]
uri = "tcp://old.example:11010"

# <<< auto-peers <<<

[flags]
dev_name = "et_home"
EOF
printf '%s\n' 'TIANXUAN2' >"$base/auto-peers/required-peers"
printf '%s\n' '10.00|1|tcp|tcp://good.example:11010|tcp://4.4.4.4:11010' \
    >"$base/auto-peers/results.txt"
AUTO_PEERS_VERIFY_WAIT=1 run_peers apply >/dev/null 2>&1
cfg=$base/config.toml
check "offline peer: refresh applied without rollback" contains 'good.example' "$cfg"
check "offline peer: check skipped notice logged" sh -c "grep -q 'required peer offline before refresh' '$base/logs/ops.log'"

# ---------------------------------------------------------------------------
# 6. Scheduled gate: healthy relays skip the probe.
new_case
write_config "$base/config.toml" <<'EOF'
[network_identity]
network_name = "home-test"

[[peer]]
uri = "udp://183.230.36.171:11010"

# >>> auto-peers >>>
[[peer]]
uri = "tcp://auto.example:11010"

# <<< auto-peers <<<
EOF
date +%s >"$base/auto-peers/last-probe"
printf '%s\n' \
    'Connector {' '  url: Some(' '    Url {' '      url: "tcp://auto.example:11010",' '    },' '  ),' '  status: Connected,' '},' \
    >"$base/fake/connectors.txt"
printf '%s\n' '{"hostname": "TIANXUAN2", "ipv4": "10.173.243.1"}' >"$base/fake/peers.json"
printf '%s\n' 'TIANXUAN2' >"$base/auto-peers/required-peers"
run_peers check >/dev/null 2>&1
check "gate: healthy relays skip refresh" sh -c "grep -q 'scheduled probe skipped' '$base/logs/ops.log'"
check "gate: next-run scheduled in the future" \
    sh -c "[ \$(cat '$base/auto-peers/next-run') -gt \$(date +%s) ]"
check "gate: config untouched" sh -c "grep -Fq 'tcp://auto.example:11010' '$base/config.toml'"

# 6b. Stale probe age forces a refresh attempt; unreachable status page keeps config.
: >"$base/fake/connectors.txt"
printf '%s\n' '{"hostname": "TIANXUAN2", "ipv4": "10.173.243.1"}' >"$base/fake/peers.json"
date +%s >"$base/auto-peers/last-probe"
echo 0 >"$base/auto-peers/last-probe"
run_peers check >/dev/null 2>&1
check "gate: stale probe tries the status page" sh -c "grep -q 'status page unavailable' '$base/logs/ops.log'"
check "gate: unreachable page keeps existing peers" sh -c "grep -Fq 'tcp://auto.example:11010' '$base/config.toml'"
check "gate: retry scheduled" \
    sh -c "[ \$(cat '$base/auto-peers/next-run') -le \$(( \$(date +%s) + 700 )) ]"

# ---------------------------------------------------------------------------
# 7. WebUI save keeps auto peers and rewrites only fixed peers.
new_case
write_config "$base/config.toml" <<'EOF'
hostname = "android-home"
ipv4 = "10.173.243.2/24"

[network_identity]
network_name = "home-test"
network_secret = "x"

[[peer]]
uri = "udp://183.230.36.171:11010"

# >>> auto-peers >>>
[[peer]]
uri = "tcp://auto.example:11010"

# <<< auto-peers <<<

[flags]
dev_name = "et_home"
enable_encryption = true
EOF
MODDIR=$mod EASYTIER_BASE=$base EASYTIER_CORE=$mod/bin/easytier-core \
    EASYTIER_CLI=$mod/bin/easytier-cli \
    /system/bin/sh "$mod/scripts/apply-config.sh" \
    "peer=udp://183.230.36.171:11010,tcp://second.example:11010" >"$CASE/out.txt" 2>&1
cfg=$base/config.toml
check "apply-config: reports SAVED" contains 'SAVED' "$CASE/out.txt"
check "apply-config: new fixed peer written" contains 'tcp://second.example:11010' "$cfg"
check "apply-config: auto block preserved" contains 'tcp://auto.example:11010' "$cfg"
check "apply-config: old fixed peer replaced" \
    sh -c "[ \$(grep -c '183.230.36.171' '$cfg') -eq 1 ]"
check "apply-config: only one fixed block added" \
    sh -c "[ \$(awk '/# >>> auto-peers >>>/{exit} /^\[\[peer\]\]/{n++} END{print n+0}' '$cfg') -eq 2 ]"

# 7b. Clearing fixed peers is allowed and leaves the auto block alone.
MODDIR=$mod EASYTIER_BASE=$base EASYTIER_CORE=$mod/bin/easytier-core \
    EASYTIER_CLI=$mod/bin/easytier-cli \
    /system/bin/sh "$mod/scripts/apply-config.sh" "peer=" >"$CASE/out.txt" 2>&1
cfg=$base/config.toml
check "apply-config: empty fixed list accepted" contains 'SAVED' "$CASE/out.txt"
check "apply-config: fixed peers removed" not_contains '183.230.36.171' "$cfg"
check "apply-config: auto block still intact" contains 'tcp://auto.example:11010' "$cfg"

# 7c. Invalid peer format is rejected.
MODDIR=$mod EASYTIER_BASE=$base EASYTIER_CORE=$mod/bin/easytier-core \
    EASYTIER_CLI=$mod/bin/easytier-cli \
    /system/bin/sh "$mod/scripts/apply-config.sh" "peer=not-a-uri" >"$CASE/out.txt" 2>&1
rc=$?
check "apply-config: invalid peer rejected" sh -c "[ $rc -ne 0 ]"

# ---------------------------------------------------------------------------
# 8. status.sh exposes fixed and auto peers separately.
new_case
write_config "$base/config.toml" <<'EOF'
[network_identity]
network_name = "home-test"
network_secret = "x"

[[peer]]
uri = "udp://183.230.36.171:11010"

# >>> auto-peers >>>
[[peer]]
uri = "tcp://auto.example:11010"

# <<< auto-peers <<<

[flags]
enable_encryption = true
EOF
printf '%s\n' 'TIANXUAN2' >"$base/auto-peers/required-peers"
json=$(MODDIR=$mod EASYTIER_BASE=$base EASYTIER_CLI=$mod/bin/easytier-cli \
    /system/bin/sh "$mod/scripts/status.sh" 2>/dev/null)
check "status: fixedPeers array" sh -c "printf '%s' '$json' | grep -Fq '\"fixedPeers\":[\"udp://183.230.36.171:11010\"]'"
check "status: autoPeers array" sh -c "printf '%s' '$json' | grep -Fq '\"autoPeers\":[\"tcp://auto.example:11010\"]'"
check "status: required peer listed" sh -c "printf '%s' '$json' | grep -Fq '\"required\":[\"TIANXUAN2\"]'"
check "status: valid JSON" sh -c "printf '%s' '$json' | python3 -c 'import json,sys; json.load(sys.stdin)'"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
