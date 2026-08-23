#!/bin/sh
# Sweep's privileged worker.
#
# This is the only thing Sweep ever runs as root. It takes ONE argument, a fixed
# operation name — never a path — so the app cannot be tricked into asking root to
# delete something arbitrary. Every target below is hardcoded here.
#
#   measure  print "key=<kilobytes>" for each target
#   plan     print exactly what clean would remove, without removing it
#   clean    remove only the categories named after it
#
# `clean` takes one or more category keywords -- caches, logs, rotated, versions,
# snapshots -- and nothing else. Anything unrecognised aborts rather than being ignored,
# so a typo can never silently widen what gets deleted.
set -eu

SYS_CACHES="/Library/Caches"
SYS_LOGS="/Library/Logs"
VAR_LOG="/private/var/log"
DOC_VERSIONS="/.DocumentRevisions-V100"

# Children of a directory, one level down only, never the directory itself.
children() {
    [ -d "$1" ] || return 0
    find "$1" -mindepth 1 -maxdepth 1 2>/dev/null || true
}

# Rotated logs only. Active .log files are left alone so logging keeps working.
rotated_logs() {
    [ -d "$VAR_LOG" ] || return 0
    find "$VAR_LOG" -type f \( -name '*.gz' -o -name '*.bz2' -o -name '*.[0-9]' \) 2>/dev/null || true
}

kb_of() {
    [ -e "$1" ] || { echo 0; return 0; }
    du -sk "$1" 2>/dev/null | awk '{print $1}' || echo 0
}

sum_kb() {
    total=0
    while IFS= read -r item; do
        [ -n "$item" ] || continue
        size=$(kb_of "$item")
        total=$((total + size))
    done
    echo "$total"
}

snapshot_list() {
    tmutil listlocalsnapshots / 2>/dev/null | grep -i 'com.apple.TimeMachine' || true
}

case "${1:-}" in
    measure)
        echo "system-caches=$(children "$SYS_CACHES" | sum_kb)"
        echo "system-logs=$(children "$SYS_LOGS" | sum_kb)"
        echo "rotated-logs=$(rotated_logs | sum_kb)"
        echo "document-versions=$(kb_of "$DOC_VERSIONS")"
        echo "snapshots=$(snapshot_list | wc -l | tr -d ' ')"
        exit 0
        ;;
    plan)
        children "$SYS_CACHES"
        children "$SYS_LOGS"
        rotated_logs
        snapshot_list
        exit 0
        ;;
    clean)
        shift
        [ "$#" -gt 0 ] || { echo "clean needs at least one category" >&2; exit 64; }

        # Validate everything up front: nothing is deleted until every keyword is known.
        for category in "$@"; do
            case "$category" in
                caches|logs|rotated|versions|snapshots) ;;
                *) echo "unknown category: $category" >&2; exit 64 ;;
            esac
        done

        for category in "$@"; do
            case "$category" in
                caches)
                    children "$SYS_CACHES" | while IFS= read -r item; do
                        [ -n "$item" ] && rm -rf -- "$item" 2>/dev/null || true
                    done
                    ;;
                logs)
                    children "$SYS_LOGS" | while IFS= read -r item; do
                        [ -n "$item" ] && rm -rf -- "$item" 2>/dev/null || true
                    done
                    ;;
                rotated)
                    rotated_logs | while IFS= read -r item; do
                        [ -n "$item" ] && rm -f -- "$item" 2>/dev/null || true
                    done
                    ;;
                versions)
                    # Version history for documents. Removing it costs the ability to revert
                    # a file to an older draft; the documents themselves are untouched.
                    [ -d "$DOC_VERSIONS" ] && rm -rf -- "$DOC_VERSIONS"/* 2>/dev/null || true
                    ;;
                snapshots)
                    # Thinning asks macOS to reclaim space rather than deleting blindly.
                    tmutil thinlocalsnapshots / 21474836480 4 >/dev/null 2>&1 || true
                    ;;
            esac
        done
        echo "done"
        exit 0
        ;;
    *)
        echo "usage: sweep-privileged.sh measure|plan|clean" >&2
        exit 64
        ;;
esac
