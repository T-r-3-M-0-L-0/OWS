#!/bin/sh

OWS_FAST_CONFIG=/etc/config/adblock-fast
OWS_FAST_INIT=/etc/init.d/adblock-fast

adblock_fast_revision() {
    [ -s "$OWS_FAST_CONFIG" ] && [ ! -L "$OWS_FAST_CONFIG" ] || return 1
    sha256sum "$OWS_FAST_CONFIG" | cut -d ' ' -f 1
}

adblock_fast_selection_valid() {
    local revision=${1%%:*} flags=${1#*:}
    case "$revision" in *[!a-f0-9]*) return 1 ;; esac
    case "$flags" in 0:0|0:1|1:0|1:1) ;; *) return 1 ;; esac
    [ "${#revision}" -eq 64 ]
}

adblock_fast_load_file() {
    local init_action=stop
    adblock_live_copy "$1" "$OWS_FAST_CONFIG" || return 1
    if adblock_fast_enabled; then init_action=restart; fi
    timeout -k 3 120 "$OWS_FAST_INIT" "$init_action"
}

adblock_fast_verify_dns() {
    adblock_live_resolves 53 || { echo 'Локальный DNS на порту 53 не подтвердил разрешение имён.'; return 1; }
}

adblock_fast_verify_filter() {
    local attempt status backend
    for attempt in 1 2 3; do
        status=$(timeout -k 1 3 ubus -S call service list '{"name":"adblock-fast"}' 2>/dev/null |
            jq -r '.["adblock-fast"].data as $data |
                if ($data.errors // [] | length) > 0 then "statusFail" else $data.status // "" end') || status=''
        case "$status" in
            statusSuccess) return 0 ;;
            statusFail) break ;;
            '')
                backend=$(uci -q get adblock-fast.config.dns || echo dnsmasq.servers)
                case "$backend" in
                    dnsmasq.servers|dnsmasq.conf|dnsmasq.addnhosts) if ows_dns_list >/dev/null; then return 0; fi ;;
                esac
                ;;
        esac
        if [ "$attempt" -lt 3 ]; then sleep 1; fi
    done
    echo 'AdBlock Fast не подтвердил, что список блокировки активен.'
    return 1
}

adblock_fast_apply_file() {
    adblock_fast_load_file "$1" && adblock_fast_verify_dns || return 1
    if adblock_fast_enabled; then adblock_fast_verify_filter; fi
}

adblock_fast_restore_file() {
    adblock_fast_load_file "$1" || return 1
    adblock_fast_verify_dns || echo 'Настройки восстановлены. DNS требуется отдельная проверка.'
}

adblock_fast_recover() {
    [ ! -f "$STATE/adblock-fast.pending" ] ||
        ows_vpn_recover_file "$STATE/adblock-fast.pending" adblock_fast_restore_file
}

adblock_fast_save() (
    umask 077
    local selection=$1 expected=${1%%:*} force=${1##*:} enabled work flags
    flags=${selection#*:}
    enabled=${flags%:*}
    adblock_fast_selection_valid "$selection" && [ -x "$OWS_FAST_INIT" ] || exit 1
    [ -z "$(uci -q changes adblock-fast)" ] && [ "$(adblock_fast_revision)" = "$expected" ] ||
        { echo 'Конфигурация AdBlock Fast изменилась. Обновите настройки.'; exit 1; }
    if [ "$enabled" = 1 ]; then adblock_fast_compatible || exit 1; fi
    work=$(mktemp -d "$RUN/.adblock-fast.XXXXXX") || exit 1
    trap 'rm -rf "$work"' EXIT
    trap 'exit 1' INT TERM HUP
    mkdir "$work/config" "$work/delta" "$work/override" &&
        cp -p "$OWS_FAST_CONFIG" "$work/config/adblock-fast" || exit 1
    staged() { uci -q -c "$work/config" -t "$work/delta" -C "$work/override" "$@"; }
    [ "$(staged get adblock-fast.config)" = adblock-fast ] || exit 1
    staged set "adblock-fast.config.enabled=$enabled" && staged set "adblock-fast.config.force_dns=$force" &&
        staged commit adblock-fast || exit 1
    [ "$(adblock_fast_revision)" = "$expected" ] && [ -z "$(uci -q changes adblock-fast)" ] || exit 1
    if cmp -s "$work/config/adblock-fast" "$OWS_FAST_CONFIG"; then exit 0; fi
    if [ "$enabled" = 1 ]; then adblock_fast_verify_dns || exit 1; fi
    ows_vpn_commit_file "$OWS_FAST_CONFIG" "$work/config/adblock-fast" "$STATE/adblock-fast.pending" \
        "$STATE/adblock-fast.previous" adblock_fast_apply_file adblock_fast_restore_file
)

adblock_fast_refresh() {
    [ -x "$OWS_FAST_INIT" ] && adblock_fast_enabled && adblock_fast_compatible || return 1
    adblock_fast_verify_dns && timeout -k 3 120 "$OWS_FAST_INIT" dl &&
        adblock_fast_verify_dns && adblock_fast_verify_filter
}
