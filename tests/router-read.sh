#!/bin/sh
set -eu

failed=0
rpc() { ubus -S -t 8 call ows "$1" "$2"; }

expect() {
    local name=$1 result=$2 filter=$3
    if printf '%s\n' "$result" | jq -e "if type == \"object\" and (.error == null) then ($filter) else false end" >/dev/null; then
        printf 'OK %s\n' "$name"
    else
        printf 'FAIL %s\n' "$name" >&2
        failed=1
    fi
}

read_expect() {
    local name=$1 method=$2 request=$3 filter=$4 result
    if result=$(rpc "$method" "$request"); then expect "$name" "$result" "$filter"
    else printf 'FAIL %s (RPC)\n' "$name" >&2; failed=1; fi
}

zapret2() {
    local data presets
    data=$(rpc zapret_module_info '{"id":"zapret2"}') || data='{}'
    expect 'Zapret2 service and packages' "$data" '.id == "zapret2" and (.format|type=="string")'
    if ! printf '%s\n' "$data" | jq -e '.installed == true' >/dev/null; then
        echo 'SKIP Zapret2 installed features (package absent)'
        return
    fi
    expect 'Zapret2 native view' "$data" '.native_view == "view.zapret2.loader" or .native_view == "view.zapret2.settings"'
    if printf '%s\n' "$data" | jq -e '.repair_needed == true' >/dev/null; then
        echo 'NOTE Zapret2 native interface is incomplete or installation is pending'
    elif printf '%s\n' "$data" | jq -e '.reference_ui_available == true' >/dev/null; then
        echo 'NOTE An alternative native interface is installed for Zapret2'
    fi
    presets=$(rpc zapret_presets '{}') || presets='{}'
    expect 'Zapret2 presets and strategy switches' "$presets" '
        (.revision | type == "string") and (.presets | type == "array") and
        (.profiles | type == "array" and all(.[]; (.enabled | type == "boolean")))'
    if printf '%s\n' "$presets" | jq -e '(.presets // []) | index("all-off") != null' >/dev/null; then
        read_expect 'Zapret2 preset preview' zapret_preset_preview '{"name":"all-off"}' '
            (.token | type == "string") and (.changes | type == "array")'
    else
        echo 'SKIP Zapret2 preset preview (all-off preset absent)'
    fi
    read_expect 'Zapret2 constructor status' zapret_constructor '{"topic":"status"}' '.available == true and (.builder|type=="object")'
    read_expect 'Zapret2 comparison catalog' zapret_constructor '{"topic":"compare-catalog"}' '
        (.profiles|type=="array") and (.lists|type=="array")'
    read_expect 'Zapret2 comparison status' zapret_constructor '{"topic":"compare-status"}' '
        (.running|type=="boolean") and (.history|type=="array")'
    read_expect 'Zapret2 classifier status' zapret_constructor '{"topic":"classify-status"}' '(.running|type=="boolean")'
    read_expect 'Zapret2 NFQUEUE filters' zapret_constructor '{"topic":"nfq-status"}' '
        (.tcp|type=="string") and (.udp|type=="string") and (.can_rollback|type=="boolean")'
}

steer() {
    local data editor output request
    data=$(rpc vpn_state '{"id":"steer"}') || data='{}'
    expect 'steer service and capabilities' "$data" '.schema == 1 and (.installed|type=="boolean")'
    if ! printf '%s\n' "$data" | jq -e '.installed and .configured' >/dev/null; then
        echo 'SKIP steer configured features (engine or configuration absent)'
        return
    fi
    expect 'steer runtime routes, lists and channels' "$data" '
        (.outputs|type=="array") and (.routes|type=="array") and (.channels|type=="array") and
        (.working_lists|type=="array") and (.dns_sources|type=="array")'
    editor=$(rpc vpn_editor '{"id":"steer"}') || editor='{}'
    expect 'steer editor, services, devices and exclusions' "$editor" '
        (.revision|type=="string") and (.outputs|type=="array") and (.services|type=="array") and
        (.devices|type=="array") and (.dns|type=="object") and
        (.policy | type == "object" and has("exclusions"))'
    output=$(printf '%s\n' "$editor" | jq -r '[.outputs[]? | select(.subscription == true) | .id][0] // ""')
    if [ -z "$output" ]; then echo 'SKIP steer subscription page (subscription absent)'; return; fi
    request=$(jq -nc --arg target "$output:1" '{id:"steer",target:$target}')
    read_expect 'steer subscription page' vpn_nodes "$request" '(.total | type == "number") and (.nodes | type == "array")'
}

system() {
    read_expect 'System modules and VPN exclusions' system_info '{}' '
        (.network.vpn == "on" or .network.vpn == "off") and (.control|type=="object") and
        (.quic|type=="object") and (.ipv6|type=="object") and (.zram|type=="object")'
    read_expect 'Service overview and error history' services_status '{}' '
        (.services|type=="array" and all(.[]; (.errors|type=="array")))'
}

if [ "$#" = 0 ]; then set -- zapret2 steer system; fi
for section do
    case "$section" in zapret2|steer|system) "$section" ;; *) echo "Unknown section: $section" >&2; exit 2 ;; esac
done
exit "$failed"
