#!/bin/sh
set -eu

src=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM

assert() { "$@" || { printf 'Assertion failed: %s\n' "$*" >&2; exit 1; }; }

test_zapret_install() (
    fixture_format=$1
    root=$work/zapret-$fixture_format
    RUN=$root/run STATE=$root/state LIB=$root/lib
    native=$root/www/luci-static/resources/view/zapret2
    mkdir -p "$RUN/packages/zapret2" "$STATE" "$LIB" "$root/etc/init.d" "$root/etc/config" "$native"
    sed -e "s|/etc/|$root/etc/|g" -e "s|/www/|$root/www/|g" \
        "$src/adapters/zapret-module.sh" > "$root/module.sh"
    . "$root/module.sh"
    zapret_module_manager() { printf '%s\n' "$fixture_format"; }
    zapret_module_version() { echo fixture; }
    zapret_module_running() { return 1; }
    lock_zapret2() { :; }

    cat > "$LIB/packages.sh" <<'EOF'
ows_install_local_packages() {
    printf 'packages\n' >> "$root/trace"
    : > "$root/etc/init.d/zapret2"
    chmod +x "$root/etc/init.d/zapret2"
    printf 'stock\n' > "$root/etc/config/zapret2"
    printf 'loader\n' > "$native/loader.js"
}
EOF
    cat > "$LIB/zapret2-reference.sh" <<'EOF'
OWS_ZAPRET2_VERSION=fixture
zapret2_reference_defaults() {
    printf '%s\n' "$1" >> "$root/trace"
    [ -e "$root/resources-ok" ]
}
zapret2_reference_luci() {
    printf 'luci\n' >> "$root/trace"
    [ -e "$root/luci-ok" ] || return 1
    for file in main.js lists.js app.js service.js; do printf 'asset\n' > "$native/$file"; done
    printf '{"luci_app_version":"1.0.7-r2.ows.1"}\n' > "$native/version.json"
}
EOF
    (
        cd "$RUN/packages/zapret2"
        printf 'fixture\n' > version
        printf 'core\n' > "core.$fixture_format"
        printf 'luci\n' > "luci.$fixture_format"
        sha256sum "core.$fixture_format" "luci.$fixture_format" > SHA256SUMS
    )
    if zapret_module_install zapret2; then exit 1; fi
    assert test -d "$STATE/zapret2-install.pending"
    assert test -s "$RUN/packages/zapret2/core.$fixture_format"
    assert test "$(zapret_module_download_scope zapret2)" = ''
    printf 'user profile\n' > "$root/etc/config/zapret2"
    : > "$root/resources-ok"
    if zapret_module_execute zapret2:install-latest; then exit 1; fi
    assert test -f "$STATE/zapret2-install.pending/resources-done"
    : > "$root/luci-ok"
    assert zapret_module_execute zapret2:install-latest
    assert zapret_module_complete zapret2
    mkdir -p "$root/etc/ows/zapret2-install.pending"
    if (unset STATE; zapret_module_complete zapret2); then exit 1; fi
    rmdir "$root/etc/ows/zapret2-install.pending"
    (unset STATE; assert zapret_module_complete zapret2)
    assert test ! -e "$RUN/packages/zapret2"
    assert test "$(cat "$root/etc/config/zapret2")" = 'user profile'
    assert test "$(tr '\n' ' ' < "$root/trace")" = 'packages fresh merge luci luci '
    printf '{"luci_app_version":"1.0.7-r2.custom"}\n' > "$native/version.json"
    assert zapret2_module_overlay_present
    if zapret2_module_overlay_ready; then exit 1; fi
    printf 'Zapret2 resumes failed resource and LuCI stages (%s)\n' "$fixture_format"
)

test_queue() (
    root=$work/queue
    mkdir "$root"
    sed '/^case "\${1:-}" in/,$d' "$src/bin/ows" > "$root/worker.sh"
    . "$root/worker.sh"
    RUN=$root/run STATE=$root/state LIB=$root/lib QUEUE=$root/run/queue JOBS=$root/run/jobs
    mkdir "$LIB"
    . "$src/adapters/queue-locks.sh"
    strategy_running() { return 1; }
    stgws_probes_running() { return 1; }
    queue_profile_start() { :; }
    queue_profile_stop_sampler() { :; }
    printf 'queue_clock_ms() { echo 0; }\n' > "$LIB/queue-metrics.sh"
    : > "$LIB/zapret-constructor.sh"
    : > "$LIB/doh.sh"
    printf 'doh_watch() { printf "doh\\n" >> "$root/trace"; }\n' > "$LIB/doh-live.sh"
    : > "$LIB/packages.sh"
    cat > "$LIB/zapret-module.sh" <<'EOF'
zapret_module_action_allowed() { :; }
zapret_module_download_scope() { echo all; }
zapret_module_prepare_download() { :; }
zapret_module_install() { printf 'install\n' >> "$root/trace"; }
zapret_module_download() {
    [ "$*" = 'zapret2 all prepared' ] || return 1
    : > "$root/download-running"
    for attempt in 1 2 3 4 5; do
        if [ -e "$root/download-release" ]; then
            printf 'download\n' >> "$root/trace"
            return 0
        fi
        sleep 1
    done
    return 1
}
EOF
    for serial in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16; do enqueue dns check >/dev/null; done
    if enqueue dns check >/dev/null 2>&1; then exit 1; fi
    doh=$(enqueue doh watch)
    assert test "$doh" = "$(enqueue doh watch)"
    assert writer_pass priority
    assert grep -q '"phase":"done"' "$JOBS/$doh/status.json"
    rm -f "$QUEUE"/*
    : > "$root/trace"

    job=$(enqueue zapret-module zapret2 install-latest)
    assert writer_pass normal
    assert test -f "$JOBS/$job/package-scope"
    process_diagnostic "$job" zapret-module zapret2:install-latest &
    downloader=$!
    for attempt in 1 2 3 4; do
        if [ -f "$root/download-running" ]; then break; fi
        sleep 1
    done
    assert test -f "$root/download-running"
    doh=$(enqueue doh watch)
    assert writer_pass priority
    assert grep -q '"phase":"done"' "$JOBS/$doh/status.json"
    : > "$root/download-release"
    assert wait "$downloader"
    assert test -f "$JOBS/$job/package-ready"
    assert writer_pass normal
    assert grep -q '"phase":"done"' "$JOBS/$job/status.json"
    assert test "$(tr '\n' ' ' < "$root/trace")" = 'doh download install '
    echo 'DoH has reserved queue capacity and runs during package download'
)

test_steer() (
    . "$src/adapters/steer-recovery.sh"
    OWS_STEER_SPEC=$work/steer.json
    cat > "$OWS_STEER_SPEC" <<'EOF'
{"outputs":{"vless":{"kind":"tunnel"},"warp":{"kind":"tunnel"},"unused":{"kind":"tunnel"}},"rules":[{"out":"vless"},{"out":"warp"},{"out":"unused","enabled":false},{"out":"direct"}]}
EOF
    timeout() {
        jq -nc --argjson vless "$vless" --argjson warp "$warp" \
            '{code:0,stdout:({outputs:{vless:{up:$vless},warp:{up:$warp},unused:{up:true}}}|tojson)}'
    }
    vless=false warp=false
    assert test "$(steer_runtime_health)" = down
    vless=true
    assert test "$(steer_runtime_health)" = partial
    warp=true
    assert test "$(steer_runtime_health)" = up
    echo 'Steer health uses only outputs assigned to active rules'
)

test_steer_rollback() (
    . "$src/adapters/vpn.sh"
    . "$src/adapters/steer-live.sh"
    OWS_STEER_LIVE=$work/steer-rollback
    OWS_STEER_SPEC=$OWS_STEER_LIVE/spec.json
    mkdir "$OWS_STEER_LIVE"
    printf '{"previous":true}\n' > "$OWS_STEER_SPEC"
    printf '{"candidate":true}\n' > "$OWS_STEER_LIVE/candidate.json"
    steer_load_live_spec() { cp "$1" "$OWS_STEER_SPEC"; }
    steer_health() { return 1; }
    timeout() { printf '%s\n' '{"code":0,"stdout":"{}"}'; }
    nft() { test "$*" = '-t list table inet steer'; }
    result=0
    steer_commit_live "$OWS_STEER_LIVE/candidate.json" || result=$?
    assert test "$result" -eq 1
    assert grep -Fxq '{"previous":true}' "$OWS_STEER_SPEC"
    assert test ! -e "$OWS_STEER_LIVE/update.pending"
    cp "$OWS_STEER_SPEC" "$OWS_STEER_LIVE/update.pending"
    assert steer_live_recover
    assert test ! -e "$OWS_STEER_LIVE/update.pending"
    echo 'Steer rollback verifies the local service and restores the queue during an upstream failure'
)

test_vpn_socket_skip() (
    . "$src/adapters/network-compat.sh"
    RUN=$work/vpn-socket
    OWS_NET_CGROUP_ROOT=$RUN/cgroups
    mkdir -p "$OWS_NET_CGROUP_ROOT/steer" "$OWS_NET_CGROUP_ROOT/sing-box" "$OWS_NET_CGROUP_ROOT/unrelated"
    network_nft_mark() { echo 0x50000000; }
    nft() {
        case "$*" in
            '-t list table inet ows_zskip_steer') test -f "$RUN/table" ;;
            '-c -f '*)
                echo check >> "$RUN/calls"
                grep -Fq 'socket cgroupv2 level 2 "services/steer" meta mark set meta mark | 0x50000000' "$3" &&
                    grep -Fq 'socket cgroupv2 level 2 "services/sing-box" meta mark set meta mark | 0x50000000' "$3" &&
                    ! grep -q 'services/unrelated' "$3" &&
                    [ ! -f "$RUN/unsupported" ] ;;
            '-f -') grep -qx 'destroy table inet ows_zskip_steer' && rm -f "$RUN/table" ;;
            '-f '*) : > "$RUN/table" ;;
            *) return 1 ;;
        esac
    }
    assert test "$(network_vpn_socket_state)" = waiting
    : > "$RUN/unsupported"
    assert network_vpn_socket_sync on
    assert test "$(network_vpn_socket_state)" = unsupported
    assert network_vpn_socket_sync on
    assert test "$(wc -l < "$RUN/calls")" -eq 1
    rm -f "$RUN/unsupported"
    assert network_vpn_socket_sync on force
    assert test "$(network_vpn_socket_state)" = active
    rm -f "$RUN/table"
    assert test "$(network_vpn_socket_state)" = waiting
    assert network_vpn_socket_sync on
    mv "$OWS_NET_CGROUP_ROOT/sing-box" "$RUN/old-cgroup"
    mkdir "$OWS_NET_CGROUP_ROOT/sing-box"
    assert test "$(network_vpn_socket_state)" = waiting
    assert network_vpn_socket_sync on
    assert test "$(network_vpn_socket_state)" = active
    assert network_vpn_socket_sync off
    assert test ! -e "$RUN/table"
    assert test ! -e "$RUN/steer-zskip"
    echo 'VPN socket exclusions match supported services and recover after reload or cgroup replacement'
)

test_adblock() (
    . "$src/adapters/vpn.sh"
    . "$src/adapters/adblock-fast.sh"
    OWS_FAST_CONFIG=$work/adblock-current OWS_FAST_INIT=$work/adblock-init
    printf 'previous\n' > "$OWS_FAST_CONFIG"
    printf 'candidate\n' > "$work/adblock-new"
    adblock_live_copy() { cp "$1" "$2"; }
    adblock_fast_enabled() { :; }
    timeout() { return 0; }
    adblock_live_resolves() { grep -qx previous "$OWS_FAST_CONFIG"; }
    if ows_vpn_commit_file "$OWS_FAST_CONFIG" "$work/adblock-new" "$work/adblock-pending" \
        "$work/adblock-backup" adblock_fast_apply_file adblock_fast_restore_file; then exit 1; fi
    assert grep -qx previous "$OWS_FAST_CONFIG"
    assert test ! -e "$work/adblock-pending"
    adblock_live_resolves() { return 0; }
    timeout() {
        if [ "$4" = ubus ]; then
            printf '{"adblock-fast":{"data":{"status":"statusSuccess","errors":[{"code":"errorDownloadingList"}]}}}\n'
        fi
    }
    if ows_vpn_commit_file "$OWS_FAST_CONFIG" "$work/adblock-new" "$work/adblock-pending" \
        "$work/adblock-backup" adblock_fast_apply_file adblock_fast_restore_file; then exit 1; fi
    assert grep -qx previous "$OWS_FAST_CONFIG"
    assert test ! -e "$work/adblock-pending"
    echo 'AdBlock Fast restores its previous settings when DNS fails'
)

test_package_budget() (
    . "$src/adapters/packages.sh"
    ows_staging_limit() { echo 2048; }
    ows_download_https() { dd if=/dev/zero of="$2" bs=1024 count=1 2>/dev/null; }
    assert ows_download_staged https://example.org/package "$work/package" 1024
    if ows_download_staged https://example.org/package "$work/over-budget" 4096; then exit 1; fi
    assert test ! -e "$work/over-budget"
    if ows_download_staged https://example.org/package "$work/wrong-size" 2048; then exit 1; fi
    echo 'Package preparation rejects insufficient space and mismatched sizes'
)

test_package_transport() (
    . "$src/adapters/packages.sh"
    timeout() { shift 3; "$@"; }
    curl() { printf 'curl: (6) Could not resolve host: api.github.com\n' >&2; return 6; }
    if ows_download_https https://api.github.com/repos/example "$work/dns-error" > "$work/transport-log" 2>&1; then exit 1; fi
    assert grep -Fq 'Ошибка DNS при загрузке с api.github.com' "$work/transport-log"
    assert test "$(wc -l < "$work/transport-log")" -eq 1
    assert test ! -e "$work/dns-error"
    ows_missing_packages() { echo unzip; }
    ows_ensure_tools() { : > "$work/dependencies-touched"; }
    if ows_ensure_download_tools api.github.com curl unzip; then exit 1; fi
    assert test ! -e "$work/dependencies-touched"

    apk() {
        printf '%s\n' "$*" >> "$work/apk-calls"
        case "$*" in *--simulate*) return "$simulation" ;; esac
    }
    simulation=0
    assert ows_install_local_packages apk /tmp/core.apk
    assert grep -Fxq -- '--no-network --no-cache add --allow-untrusted /tmp/core.apk' "$work/apk-calls"
    simulation=1
    assert ows_install_local_packages apk /tmp/core.apk
    assert grep -Fxq -- '--no-cache add --allow-untrusted /tmp/core.apk' "$work/apk-calls"
    echo 'Package transport reports DNS errors and installs prepared APKs offline when possible'
)

test_rpcd_dependency() (
    . "$src/adapters/packages.sh"
    available=0
    ows_tool_available() { [ "$1" != rpcd ] || [ "$available" = 1 ]; }
    ows_install_repo_packages() { [ "$*" = rpcd ] && available=1; }
    assert test "$(ows_missing_packages rpcd ubus)" = rpcd
    assert ows_ensure_tools rpcd ubus
    assert test -z "$(ows_missing_packages rpcd ubus)"
    echo 'The installer resolves missing rpcd through the package manager'
)

test_flash_preflight() (
    root=$work/flash
    mkdir -p "$root"
    sed -n '/^flash_entry_kib()/,/^\[.*Install as root/{/^\[/d;p;}' "$src/install.sh" > "$root/functions.sh"
    . "$root/functions.sh"
    SRC=$root upgrade=1
    files="incoming $root/installed 644"
    dd if=/dev/zero of="$root/incoming" bs=1024 count=64 2>/dev/null
    dd if=/dev/zero of="$root/installed" bs=1024 count=128 2>/dev/null
    zapret2_reference_files() { :; }
    df() { printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\noverlay 8192 1024 %s 50%% /\n' "$free"; }
    fail() { echo "$*"; exit 1; }
    free=768
    if (flash_preflight); then exit 1; fi
    free=1024
    assert flash_preflight
    echo 'Flash preflight accounts for incoming files and both backup forms'
)

test_install_ref() (
    root=$work/remote
    mkdir -p "$root/bin" "$root/source/OWS-fixture"
    : > "$root/rc.common"
    chmod +x "$root/rc.common"
    sed "s|/etc/rc.common|$root/rc.common|g" "$src/install-remote.sh" > "$root/install-remote.sh"
    printf '#!/bin/sh\nprintf "%%s\\n" "$*"\n' > "$root/source/OWS-fixture/install.sh"
    tar -czf "$root/source.tar.gz" -C "$root/source" OWS-fixture
    printf '#!/bin/sh\necho 0\n' > "$root/bin/id"
    cat > "$root/bin/wget" <<'EOF'
#!/bin/sh
[ "$1" = -T ] && [ "$3" = -O ] || exit 1
printf '%s\n' "$5" > "$OWS_TEST_REMOTE/url"
cp "$OWS_TEST_REMOTE/source.tar.gz" "$4"
EOF
    chmod +x "$root/bin/id" "$root/bin/wget"
    export OWS_TEST_REMOTE=$root PATH=$root/bin:$PATH
    assert test "$(sh "$root/install-remote.sh" --ref v-test --check)" = '--check --luci'
    assert grep -Fqx 'https://codeload.github.com/T-r-3-M-0-L-0/OWS/tar.gz/refs/tags/v-test' "$root/url"
    sha=0123456789abcdef0123456789abcdef01234567
    assert test "$(sh "$root/install-remote.sh" --ref "$sha" --upgrade)" = '--upgrade'
    assert grep -Fqx "https://codeload.github.com/T-r-3-M-0-L-0/OWS/tar.gz/$sha" "$root/url"
    if sh "$root/install-remote.sh" --ref ../invalid; then exit 1; fi
    echo 'Remote installer selects the requested tag or full commit'
)

test_zapret_install apk
test_zapret_install ipk
test_queue
test_steer
test_steer_rollback
test_vpn_socket_skip
test_adblock
test_package_budget
test_package_transport
test_rpcd_dependency
test_flash_preflight
test_install_ref
