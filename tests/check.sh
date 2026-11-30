#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
mode=${1:-all}
case "$mode" in all|shell|ui) ;; *) echo 'Usage: sh tests/check.sh [all|shell|ui]' >&2; exit 2 ;; esac

if [ "$mode" != ui ]; then
    for path in install.sh install-remote.sh uninstall.sh bin/ows adapters/*.sh openwrt/*.sh openwrt/*.init \
        openwrt/*.rpc modules/zapret2/*.sh modules/zapret2/tools/*.sh modules/zapret2/tools/tspu-test \
        examples/*.sh tests/*.sh; do
        [ ! -f "$path" ] || busybox ash -n "$path"
    done
    busybox ash tests/smoke.sh
fi

if [ "$mode" != shell ]; then
    for path in luci/*.js modules/zapret2/ui/*.js tests/*.js; do node --check "$path"; done
    node tests/zapret-ui.js
    echo 'LuCI regression checks passed'
fi
