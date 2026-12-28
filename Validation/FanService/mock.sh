#!/bin/sh
# These commands stand in for all privileged or service-management operations.
set -eu
case "$0" in "$ROOT"/mock/*) ;; *) exit 99;; esac
case "${0##*/}" in
stat)
    if [ "$2" = %u ]; then
        case "$3" in "$ROOT"/*) ;; *) exit 99;; esac
        if [ "$FAULT" = owner ] && [ "$3" = "$TOOL" ]; then echo 501; else echo 0; fi
    else
        exec /usr/bin/stat "$@"
    fi ;;
chown)
    [ "$1" = root:wheel ] && [ -f "$2" ] && [ -f "$3" ] ;;
codesign)
    [ "$1" = --verify ] && [ "$2" = --strict ] && [ -f "$3" ] && [ "$FAULT" != signature ] ;;
ln)
    if [ "$FAULT" = conflict ] && [ "$3" = "$CONFIG" ]; then echo foreign >"$CONFIG"; fi
    exec /bin/ln "$@" ;;
launchctl)
    case "$1" in
        print|kickstart|bootout) [ "$2" = system/io.github.macfanpro.daemon ] || exit 99;;
        bootstrap) [ "$2" = system ] && [ "$3" = "$CONFIG" ] || exit 99;;
        *) exit 99;;
    esac
    echo "$1" >> "$ROOT/events"
    case "$1" in
        print) [ -f "$ROOT/loaded" ] ;;
        kickstart) [ "$FAULT" != kickstart ] && [ -f "$ROOT/loaded" ] ;;
        bootstrap)
            case "$FAULT" in
                bootstrap) exit 5 ;;
                race) echo foreign > "$ROOT/loaded"; exit 5 ;;
                swapped)
                    echo foreign > "$ROOT/foreign"
                    /bin/mv "$ROOT/foreign" "$CONFIG"
                    exit 5 ;;
            esac
            echo managed > "$ROOT/loaded" ;;
        bootout)
            [ "$FAULT" != bootout ] || exit 5
            if [ "$FAULT" != busy ]; then /bin/rm "$ROOT/loaded"; fi
            if [ "$FAULT" = replaced ]; then echo foreign > "$CONFIG"; fi ;;
    esac ;;
*) exit 99;;
esac
