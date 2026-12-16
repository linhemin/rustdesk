#!/bin/bash
# Run the package script with synthetic registrations and no live launchctl.
set -eu
script=${1:-$(dirname "$0")/service/postinstall}
test -f "$script"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sed "s|=/Library/Launch[^/]*/|=$work/|g" "$script" > "$work/postinstall"
cd "$work"
grep -q "^daemon=$work/" postinstall
grep -q "^agent=$work/" postinstall
daemon=com.carriez.RustDesk_service
agent=com.carriez.RustDesk_server
stat() { echo "${console:-501}"; }
sleep() { :; }
launchctl() {
    case "$1" in
        print-disabled) echo "\"${disabled:-none}\" => disabled" ;;
        print)
            [[ "$2" == gui/501 ]] && return 0
            [[ -z "${unloaded:-}" || -f "${2##*/}.loaded" ]] || return 1
            if [[ "$2" == system/* ]]; then echo 'pid = 11'; else echo 'pid = 22'; fi ;;
        bootstrap)
            local name
            name=$(basename "$3" .plist)
            touch "$name.loaded"
            echo "bootstrap $2/$name" >> calls ;;
        kickstart) echo "kickstart $3" >> calls ;;
        *) return 99 ;;
    esac
}
lsof() {
    case "$4" in
        11) echo n/tmp/RustDesk-service/ipc_service ;;
        22) echo "n/tmp/RustDesk-501/${mock_socket:-ipc}" ;;
        *) return 1 ;;
    esac
}
check() {
    : > calls
    (source ./postinstall pkg /Applications /)
    diff -u <(printf '%s' "$1") calls
}
check ''
touch "$daemon.plist"
check ''
touch "$agent.plist"
check "$(printf 'kickstart system/%s\nkickstart gui/501/%s' "$daemon" "$agent")"$'\n'
disabled=$daemon check ''
disabled=$agent check "kickstart system/$daemon"$'\n'
console=0 check "kickstart system/$daemon"$'\n'
unloaded=1 check "$(printf 'bootstrap system/%s\nbootstrap gui/501/%s' "$daemon" "$agent")"$'\n'
mock_socket=wrong
if (source ./postinstall pkg /Applications /) 2>errors; then
    echo "Should have rejected the wrong socket" >&2
    exit 1
fi
grep -q 'timeout waiting for gui/501/' errors
echo 'Service upgrade tests passed'
