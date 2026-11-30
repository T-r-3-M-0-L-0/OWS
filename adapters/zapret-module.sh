#!/bin/sh

zapret_module_valid() {
    case "$1" in zapret|zapret2) return 0 ;; *) return 1 ;; esac
}

zapret_module_manager() {
    if command -v apk >/dev/null; then echo apk
    elif command -v opkg >/dev/null; then echo ipk
    else return 1; fi
}

zapret_module_arch() (
    [ ! -r /etc/openwrt_release ] || . /etc/openwrt_release
    arch=${DISTRIB_ARCH:-}
    case "$arch" in ''|*[!A-Za-z0-9_-]*) return 1 ;; esac
    printf '%s\n' "$arch"
)

zapret_module_running() {
    ubus -S call service list "$(printf '{"name":"%s"}' "$1")" 2>/dev/null |
        jsonfilter -e "@[\"$1\"].instances.*.running" | grep -Fxq true
}

zapret_module_repo() {
    case "$1" in
        zapret) echo remittor/zapret-openwrt ;;
        zapret2) echo Routerich ;;
        *) return 1 ;;
    esac
}

zapret_module_version() {
    case "$2" in
        apk) apk list --installed "$1" 2>/dev/null | awk -v id="$1" 'index($1,id "-")==1 {print substr($1,length(id)+2); exit}' ;;
        ipk) opkg status "$1" 2>/dev/null | awk '/^Version: / {print $2; exit}' ;;
    esac
}

zapret_module_native_view() {
    local dir=/www/luci-static/resources/view/$1
    case "$1" in
        zapret2)
            if [ -r "$dir/loader.js" ]; then
                echo view.zapret2.loader
            elif [ -r "$dir/settings.js" ] && [ -r "$dir/service.js" ] && [ -r "$dir/dmnlog.js" ]; then
                echo view.zapret2.settings
            else return 1; fi
            ;;
        zapret)
            [ -r "$dir/settings.js" ] && echo view.zapret.settings
            ;;
        *) return 1 ;;
    esac
}

zapret2_module_overlay_present() {
    local dir=${1:-/www/luci-static/resources/view/zapret2} asset
    for asset in main.js lists.js app.js service.js loader.js version.json; do
        [ -s "$dir/$asset" ] || return 1
    done
}

zapret2_module_overlay_ready() {
    local dir=${1:-/www/luci-static/resources/view/zapret2}
    zapret2_module_overlay_present "$dir" && grep -Fq '.ows.' "$dir/version.json"
}

zapret2_module_loader_present() { [ -s /www/luci-static/resources/view/zapret2/loader.js ]; }

zapret2_module_install_pending() { [ -e "${STATE:-/etc/ows}/zapret2-install.pending" ]; }

zapret_module_complete() {
    [ -x "/etc/init.d/$1" ] && zapret_module_native_view "$1" >/dev/null || return 1
    [ "$1" != zapret2 ] || { ! zapret2_module_install_pending && zapret2_module_overlay_ready; }
}

zapret_module_prepared() {
    local dir=$RUN/packages/$1 format=$2 scope=$3
    [ -s "$dir/version" ] && [ -s "$dir/SHA256SUMS" ] && [ -s "$dir/luci.$format" ] || return 1
    [ "$scope" != all ] || [ -s "$dir/core.$format" ] || return 1
    [ "$1" != zapret2 ] || [ "$(cat "$dir/version")" = "$OWS_ZAPRET2_VERSION" ] || return 1
    (cd "$dir" && sha256sum -c SHA256SUMS >/dev/null 2>&1)
}

zapret_module_info() (
    . /usr/share/libubox/jshn.sh
    . "${LIB:-/usr/lib/ows}/zapret2-reference.sh"
    id=$1
    zapret_module_valid "$id" || exit 1
    format=$(zapret_module_manager || :)
    arch=$(zapret_module_arch || :)
    prepared=$RUN/packages/$id
    init=/etc/init.d/$id
    version=$(zapret_module_version "$id" "$format")
    [ "$id" = zapret ] && other=zapret2 || other=zapret
    json_init
    json_add_string id "$id"
    json_add_string format "$format"
    json_add_string arch "$arch"
    json_add_string version "$version"
    json_add_string repository "$(zapret_module_repo "$id")"
    if [ "$id" = zapret2 ]; then
        json_add_string release_url "$(zapret2_reference_url "$format")"
        json_add_string reference_version "$OWS_ZAPRET2_VERSION"
        json_add_string reference_arch "$OWS_ZAPRET2_ARCH"
        if [ -x "$init" ] && [ "$version" != "$OWS_ZAPRET2_VERSION" ]; then
            json_add_boolean reference_mismatch 1
        fi
        if [ -x "$init" ] && [ "$version" = "$OWS_ZAPRET2_VERSION" ] && ! zapret_module_complete "$id"; then
            if zapret2_module_install_pending || ! zapret2_module_overlay_present; then
                json_add_boolean repair_needed 1
            else
                json_add_boolean reference_ui_available 1
            fi
        fi
    fi
    [ ! -x "$init" ] || json_add_boolean installed 1
    ! zapret_module_running "$id" || json_add_boolean running 1
    [ ! -x "$init" ] || ! "$init" enabled >/dev/null 2>&1 || json_add_boolean enabled 1
    if zapret_module_running "$other" || { [ -x "/etc/init.d/$other" ] && "/etc/init.d/$other" enabled >/dev/null 2>&1; }; then
        json_add_string conflict "$other"
    fi
    if [ -r "$prepared/version" ] && [ -s "$prepared/luci.$format" ] &&
        { [ -x "$init" ] || [ -s "$prepared/core.$format" ]; }; then
        downloaded=$(cat "$prepared/version")
        if [ "$id" != zapret2 ] || [ "$downloaded" = "$OWS_ZAPRET2_VERSION" ]; then
            json_add_string downloaded "$downloaded"
        fi
    fi
    if native_view=$(zapret_module_native_view "$id"); then
        json_add_string native_view "$native_view"
    fi
    json_dump
)

zapret_module_fetch() {
    case "$1" in
        https://api.github.com/repos/remittor/zapret-openwrt/releases/latest|\
        https://github.com/remittor/zapret-openwrt/releases/download/*) ;;
        *) return 1 ;;
    esac
    ows_download_staged "$1" "$2" "${3:-0}"
}

zapret_module_asset() {
    local meta=$1 name=$2 dest=$3 asset url digest size
    asset=$(jq -cer --arg name "$name" '
        [.assets[]|select(.name==$name and .size>0 and .size<=25165824)] |
        if length==1 then .[0] else empty end
    ' "$meta") || { echo "В релизе нет файла $name"; return 1; }
    url=$(printf '%s' "$asset" | jq -er '.browser_download_url | strings') || return 1
    size=$(printf '%s' "$asset" | jq -er '.size | select(floor == .)') || return 1
    digest=$(printf '%s' "$asset" | jq -er '
        .digest | strings | select(length == 71 and startswith("sha256:")) | .[7:] |
        select((explode - ("0123456789abcdef" | explode)) == [])
    ') ||
        { echo 'В публикации пакета отсутствует SHA-256'; return 1; }
    zapret_module_fetch "$url" "$dest" "$size" || { echo "Не удалось скачать $name"; return 1; }
    printf '%s  %s\n' "$digest" "$dest" | sha256sum -c -
}

zapret_module_archive_file() {
    local archive=$1 pattern=$2 file=$3 matches entry limit
    matches=$(unzip -l "$archive" | awk -v re="$pattern" '$1~/^[0-9]+$/ && $4 ~ re {print $1, $4}')
    [ "$(printf '%s\n' "$matches" | grep -c .)" = 1 ] || return 1
    set -- $matches
    [ "$#" = 2 ] && [ "$1" -gt 0 ] && [ "$1" -le 16777216 ] || return 1
    limit=$(ows_staging_limit "${file%/*}") && [ "$1" -le "$limit" ] ||
        { echo 'Недостаточно свободной RAM или места в /tmp для распаковки пакета'; return 1; }
    entry=$2
    case "$entry" in ''|-*|*[!A-Za-z0-9_./+-]*) return 1 ;; esac
    (ulimit -f "$((($1 + 511) / 512))" && unzip -p "$archive" "$entry" > "$file") &&
        [ "$(wc -c < "$file")" = "$1" ]
}

zapret_module_download_tools() {
    printf '%s\n' curl jq timeout sha256sum
    if [ "$1" = zapret ]; then printf '%s\n' unzip; fi
}

zapret_module_prepare_download() {
    local id=$1 host=packages.routerich.ru
    if [ "$id" = zapret ]; then host=api.github.com; fi
    ows_ensure_download_tools "$host" $(zapret_module_download_tools "$id")
}

zapret_module_download() (
    umask 077
    id=$1
    scope=${2:-all}
    tool_mode=${3:-}
    format=$(zapret_module_manager) && arch=$(zapret_module_arch) && repo=$(zapret_module_repo "$id") ||
        { echo 'Не удалось определить формат пакета или архитектуру OpenWrt'; exit 1; }
    . "$LIB/packages.sh"
    set -- $(zapret_module_download_tools "$id")
    if [ "$tool_mode" = prepared ]; then
        missing=$(ows_missing_packages "$@") && [ -z "$missing" ] ||
            { echo 'Изменился набор утилит для скачивания пакетов'; exit 1; }
    else
        zapret_module_prepare_download "$id" || exit 1
    fi
    ows_staging_limit "$RUN" >/dev/null || { echo 'Для подготовки пакетов нужен запас RAM и свободное место в /tmp'; exit 1; }
    mkdir -p "$RUN/packages"
    work=$(mktemp -d "$RUN/packages/.release.XXXXXX") || exit 1
    trap 'rm -rf "$work"' EXIT
    if [ "$id" = zapret ]; then
        zapret_module_fetch "https://api.github.com/repos/$repo/releases/latest" "$work/release.json" ||
            { echo "Не удалось получить описание релиза $repo с GitHub"; exit 1; }
        tag=$(jq -er '
            .tag_name | strings | select(length > 0 and length <= 48) |
            select((explode - ("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-" | explode)) == [])
        ' "$work/release.json") || { echo 'Некорректный тег релиза Zapret'; exit 1; }
        zapret_module_asset "$work/release.json" "zapret_${tag}_${arch}.zip" "$work/release.zip" || exit 1
        if [ "$scope" = all ]; then
            zapret_module_archive_file "$work/release.zip" "(^|/)zapret[-_][^/]+\\.$format$" "$work/core.$format" ||
                { echo 'В архиве нет пакета движка для выбранной версии OpenWrt'; exit 1; }
        fi
        zapret_module_archive_file "$work/release.zip" "(^|/)luci-app-zapret[-_][^/]+\\.$format$" "$work/luci.$format" ||
            { echo 'В архиве нет пакета LuCI для выбранной версии OpenWrt'; exit 1; }
    else
        . "$LIB/zapret2-reference.sh"
        tag=$OWS_ZAPRET2_VERSION
        zapret2_reference_download "$format" "$arch" "$scope" "$work" || exit 1
    fi
    printf '%s\n' "$tag" > "$work/version"
    rm -f "$work/release.json" "$work/release.zip"
    set -- "luci.$format"
    [ "$scope" != all ] || set -- "core.$format" "$@"
    (cd "$work" && sha256sum "$@" > SHA256SUMS) || exit 1
    prepared=$RUN/packages/$id
    previous=$RUN/packages/.$id.previous
    if [ -d "$prepared" ]; then
        rm -rf "$previous"
        mv "$prepared" "$previous" || exit 1
    fi
    if ! mv "$work" "$prepared"; then
        [ ! -d "$previous" ] || mv "$previous" "$prepared"
        exit 1
    fi
    rm -rf "$previous"
    printf 'Подготовлено: %s %s, %s, %s.\n' "$id" "$tag" "$arch" "$format"
)

zapret_module_check_other() {
    local other=zapret
    [ "$1" != zapret ] || other=zapret2
    if zapret_module_running "$other" || { [ -x "/etc/init.d/$other" ] && "/etc/init.d/$other" enabled >/dev/null 2>&1; }; then
        echo "Другая служба ($other) запущена или включена в автозапуск."
        return 1
    fi
}

zapret_module_drop_prepared() {
    local dir=$1 format=$2
    [ -d "$dir" ] && [ ! -L "$dir" ] || return 0
    if ! rm -f -- "$dir/core.$format" "$dir/luci.$format" "$dir/version" "$dir/SHA256SUMS"; then
        echo 'Не удалось очистить временные файлы пакетов.' >&2
    fi
    rmdir "$dir" 2>/dev/null || :
}

zapret_module_install() (
    id=$1
    init=/etc/init.d/$id
    format=$(zapret_module_manager) || exit 1
    prepared=$RUN/packages/$id
    fresh=0
    journal=$STATE/zapret2-install.pending
    set -- "$prepared/luci.$format"
    if [ "$id" = zapret2 ]; then
        . "$LIB/zapret2-reference.sh"
        if [ -x "$init" ] && [ "$(zapret_module_version "$id" "$format")" != "$OWS_ZAPRET2_VERSION" ]; then
            echo 'Установленный движок из другой сборки. Для штатного интерфейса нужен совместимый комплект Routerich.'
            exit 1
        fi
        lock_zapret2 || { echo 'Дождитесь завершения проверки Zapret2'; exit 1; }
    fi
    if zapret_module_complete "$id"; then
        zapret_module_drop_prepared "$prepared" "$format"
        echo 'Движок и штатный интерфейс LuCI уже установлены.'
        exit 0
    fi
    if [ -x "$init" ]; then
        if [ "$id" = zapret2 ] && zapret2_module_loader_present; then
            set --
        fi
    else
        zapret_module_check_other "$id" || exit 1
        set -- "$prepared/core.$format" "$@"
        if [ "$id" = zapret2 ] && [ ! -e /etc/config/zapret2 ] && [ ! -L /etc/config/zapret2 ]; then fresh=1; fi
    fi
    if [ "$#" -gt 0 ]; then
        if [ "$id" = zapret2 ]; then
            [ -r "$prepared/version" ] && [ "$(cat "$prepared/version")" = "$OWS_ZAPRET2_VERSION" ] ||
                { echo 'Скачайте комплект Routerich для OWS'; exit 1; }
        fi
        for package do
            [ -s "$package" ] || { echo 'Сначала скачайте пакеты'; exit 1; }
        done
        (cd "$prepared" && sha256sum -c SHA256SUMS) || { echo 'Проверка скачанных пакетов не прошла'; exit 1; }
    fi
    [ "$id" != zapret2 ] || { [ -d "$journal" ] || mkdir "$journal"; } || exit 1
    if [ "$#" -gt 0 ]; then
        . "$LIB/packages.sh"
        ows_install_local_packages "$format" "$@" || exit 1
    fi
    [ -x "$init" ] || { echo 'Пакеты установлены, init-служба не найдена'; exit 1; }
    if [ "$id" = zapret2 ]; then
        if [ ! -f "$journal/resources-done" ]; then
            mode=merge
            config_sum=$(sha256sum /etc/config/zapret2) || exit 1
            if [ "$fresh" = 1 ]; then
                printf '%s\n' "$config_sum" > "$journal/fresh-config.new" &&
                    mv "$journal/fresh-config.new" "$journal/fresh-config" || exit 1
            fi
            if [ "$(cat "$journal/fresh-config" 2>/dev/null)" = "$config_sum" ]; then mode=fresh; fi
            zapret2_reference_defaults "$mode" || { echo 'Не удалось подготовить конфигурацию и ресурсы пресетов'; exit 1; }
            : > "$journal/resources-done" || exit 1
        fi
        zapret2_reference_luci || { echo 'Не удалось подключить штатный интерфейс Routerich'; exit 1; }
        zapret2_module_overlay_ready && rm -f "$journal/resources-done" "$journal/fresh-config" "$journal/fresh-config.new" &&
            rmdir "$journal" || exit 1
    fi
    zapret_module_native_view "$id" >/dev/null ||
        { echo "Движок установлен, но пакет luci-app-$id не предоставил ожидаемые страницы LuCI"; exit 1; }
    zapret_module_drop_prepared "$prepared" "$format"
    echo 'Движок и штатный интерфейс LuCI установлены.'
)

zapret_module_download_scope() (
    id=$1
    format=$(zapret_module_manager) || exit 1
    [ "$id" != zapret2 ] || . "$LIB/zapret2-reference.sh"
    if [ -x "/etc/init.d/$id" ]; then
        if [ "$id" = zapret2 ]; then
            if [ "$(zapret_module_version "$id" "$format")" != "$OWS_ZAPRET2_VERSION" ]; then
                echo 'Установлена другая сборка Zapret2. Переход требует переноса существующей конфигурации.' >&2
                exit 1
            fi
        fi
        case "$id" in
            zapret2) if zapret2_module_loader_present; then exit 0; fi ;;
            *) if zapret_module_native_view "$id" >/dev/null; then exit 0; fi ;;
        esac
        scope=luci
    else
        zapret_module_check_other "$id" >&2 || exit 1
        scope=all
    fi
    if ! zapret_module_prepared "$id" "$format" "$scope"; then printf '%s\n' "$scope"; fi
)

zapret_module_action_allowed() {
    zapret_module_valid "$1" || return 1
    case "$2" in
        download|install|install-latest|start|stop|restart|enable|disable) return 0 ;;
    esac
    [ "$1" = zapret2 ] && { [ "$2" = import-resources ] || zapret_constructor_allowed "$2"; }
}

zapret_module_execute() {
    local action=$1 id command init scope
    id=${action%%:*}
    command=${action#*:}
    zapret_module_action_allowed "$id" "$command" || return 1
    init=/etc/init.d/$id
    case "$command" in
        download) zapret_module_download "$id" ;;
        install) zapret_module_install "$id" ;;
        import-resources)
            (
                . "$LIB/zapret2-reference.sh"
                [ -x "$init" ] && [ "$(zapret_module_version "$id" "$(zapret_module_manager || :)")" = "$OWS_ZAPRET2_VERSION" ] ||
                    { echo 'Для импорта нужен совместимый движок Zapret2 Routerich'; exit 1; }
                lock_zapret2 || { echo 'Дождитесь завершения проверки Zapret2'; exit 1; }
                zapret2_reference_defaults merge
            )
            ;;
        install-latest)
            scope=$(zapret_module_download_scope "$id") || return 1
            if [ -n "$scope" ]; then zapret_module_download "$id" "$scope" || return 1; fi
            zapret_module_install "$id"
            ;;
        start|restart|enable|stop|disable)
            [ -x "$init" ] || { echo 'Служба не установлена'; return 1; }
            case "$command" in start|restart|enable) zapret_module_check_other "$id" || return 1 ;; esac
            "$init" "$command"
            ;;
        *) zapret_constructor_execute "$command" ;;
    esac
}
