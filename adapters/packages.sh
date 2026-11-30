#!/bin/sh

ows_package_format() {
    if command -v apk >/dev/null; then echo apk
    elif command -v opkg >/dev/null; then echo ipk
    else return 1; fi
}

ows_install_repo_packages() {
    case "$(ows_package_format || :)" in
        apk) apk --no-cache add "$@" ;;
        ipk) opkg update && opkg install "$@" ;;
        *) echo 'Менеджер пакетов OpenWrt недоступен'; return 1 ;;
    esac
}

ows_package_for_tool() {
    case "$1" in
        timeout) echo coreutils-timeout ;;
        pgrep) echo procps-ng-pgrep ;;
        cmp) echo diffutils ;;
        mktemp|dd|sha256sum|tail) echo "coreutils-$1" ;;
        jshn|jsonfilter|ubus|uci|flock|jq|curl|unzip|rpcd) echo "$1" ;;
        *) printf 'Нет сопоставления для утилиты %s\n' "$1" >&2; return 1 ;;
    esac
}

ows_tool_available() {
    command -v "$1" >/dev/null || return 1
    case "$1" in
        timeout) timeout -k 1 1 /bin/sh -c ':' >/dev/null 2>&1 ;;
        jshn) [ -r /usr/share/libubox/jshn.sh ] ;;
        rpcd) [ -x /etc/init.d/rpcd ] ;;
    esac
}

ows_missing_packages() {
    local tool
    for tool do
        ows_tool_available "$tool" || ows_package_for_tool "$tool" || return 1
    done
}

ows_ensure_tools() {
    local packages tool
    packages=$(ows_missing_packages "$@") || return 1
    [ -n "$packages" ] || return 0
    printf 'Установка зависимостей OpenWrt: %s\n' "$(printf '%s' "$packages" | tr '\n' ' ')"
    ows_install_repo_packages $packages || {
        echo 'Установка зависимостей не удалась. Проверьте вывод менеджера пакетов.'
        return 1
    }
    for tool do
        ows_tool_available "$tool" || { printf 'Утилита %s по-прежнему недоступна\n' "$tool"; return 1; }
    done
}

ows_install_local_packages() {
    case "$1" in
        apk)
            shift
            if apk --no-network --no-cache --simulate add --allow-untrusted "$@" >/dev/null 2>&1; then
                apk --no-network --no-cache add --allow-untrusted "$@"
            else
                apk --no-cache add --allow-untrusted "$@"
            fi
            ;;
        ipk) shift; opkg update && opkg install "$@" ;;
        *) return 1 ;;
    esac
}

ows_report_download_dns_error() {
    case "$1" in
        5) printf 'Ошибка DNS при загрузке с %s: не разрешается имя прокси.\n' "$2" ;;
        6) printf 'Ошибка DNS при загрузке с %s. Проверьте DNS и WAN на роутере.\n' "$2" ;;
        *) return 1 ;;
    esac >&2
}

ows_ensure_download_tools() {
    local host=$1 missing status=0
    shift
    missing=$(ows_missing_packages "$@") || return 1
    [ -n "$missing" ] || return 0
    if command -v curl >/dev/null && command -v timeout >/dev/null; then
        timeout -k 1 10 curl -fsSI --connect-timeout 6 --max-time 8 "https://$host/" >/dev/null 2>&1 || status=$?
        if ows_report_download_dns_error "$status" "$host"; then return 1; fi
    fi
    ows_ensure_tools "$@"
}

ows_download_https() {
    case "$1" in https://?*) ;; *) return 1 ;; esac
    local url=$1 file=$2 detail host status=0
    shift 2
    detail=$(timeout -k 2 1215 curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 8 \
        --max-time 600 --speed-limit 1 --speed-time 45 --retry 1 --retry-max-time 605 \
        --max-filesize 25165824 "$@" -o "$file" "$url" 2>&1) || status=$?
    if [ "$status" != 0 ]; then
        host=${url#https://}
        if ! ows_report_download_dns_error "$status" "${host%%[/?#]*}"; then
            printf '%s\n' "${detail:-curl завершился с кодом $status.}" >&2
        fi
        return 1
    fi
    [ -s "$file" ] && [ "$(wc -c < "$file")" -le 25165824 ]
}

# Reserve memory for DNS and leave room for other users of /tmp. Recheck for each asset.
ows_staging_limit() {
    local free memory limit
    free=$(df -Pk "$1" | awk 'END{print $4}') || return 1
    memory=$(awk '$1=="MemAvailable:" {print $2; exit}' /proc/meminfo) || return 1
    [ "${free:-0}" -gt 4096 ] && [ "${memory:-0}" -gt 32768 ] || return 1
    limit=$((free - 4096))
    if [ "$limit" -gt "$((memory - 32768))" ]; then limit=$((memory - 32768)); fi
    if [ "$limit" -gt 24576 ]; then limit=24576; fi
    printf '%s\n' "$((limit * 1024))"
}

ows_download_staged() (
    local url=$1 file=$2 size=$3 limit
    limit=$(ows_staging_limit "${file%/*}") && [ "$size" -le "$limit" ] ||
        { echo 'Недостаточно свободной RAM или места в /tmp для загрузки пакета'; exit 1; }
    if [ "$size" -gt 0 ]; then limit=$size; fi
    ulimit -f "$(((limit + 511) / 512))" || exit 1
    ows_download_https "$url" "$file" --max-filesize "$limit" || exit 1
    size_read=$(wc -c < "$file") && [ "$size_read" -le "$limit" ] &&
        { [ "$size" = 0 ] || [ "$size_read" = "$size" ]; }
)

ows_check_sha256() {
    case "$1" in ''|*[!0-9a-f]*) return 1 ;; esac
    [ "${#1}" = 64 ] && printf '%s  %s\n' "$1" "$2" | sha256sum -c -
}
