#!/bin/sh
# Sweep's privileged worker.
#
# This is the only thing Sweep ever runs as root. It takes ONE argument, a fixed
# operation name — never a path — so the app cannot be tricked into asking root to
# delete something arbitrary. Every target below is hardcoded here.
#
#   measure  print "key=<kilobytes>" for each target
#   clean       remove only the categories named after it
#   app-traces  list system-level files belonging to the given bundle identifiers
#   app-clean   remove them
#
# `clean` takes one or more category keywords -- caches, logs, rotated, versions,
# snapshots -- and nothing else. Anything unrecognised aborts rather than being ignored,
# so a typo can never silently widen what gets deleted.
#
# `app-traces` and `app-clean` take bundle identifiers, never paths. Each identifier is
# validated to be identifier-shaped before use, and the script builds the paths itself from
# the fixed roots below. Root therefore still never receives a path from the app: the worst
# a caller can do is name a bundle identifier, and the reachable set is exactly these eight
# locations under it.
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

# A path read from a line is only trusted if it sits directly inside the expected folder.
# File names may contain line breaks, which would otherwise split one name into a second,
# arbitrary path for root to delete.
direct_child_of() {
    case "$2" in *"/../"*|*"/.."|*"/./"*) return 1 ;; esac
    [ "$(dirname -- "$2")" = "$1" ] && { [ -e "$2" ] || [ -L "$2" ]; }
}

# Report only completed removals; encode paths so punctuation cannot corrupt the log.
remove_logged() {
    logged_path="$1"
    logged_kb=$(kb_of "$logged_path")
    logged_encoded=$(printf '%s' "$logged_path" | /usr/bin/base64 | tr -d '\n')
    if rm -rf -- "$logged_path"; then
        printf 'removed=%s|%s\n' "$logged_kb" "$logged_encoded"
    else
        printf 'failed=0|%s\n' "$logged_encoded"
        return 1
    fi
}

# Every system location keyed by bundle identifier. Nothing here is user-supplied.
app_trace_paths() {
    id="$1"
    if [ "${keep_settings:-0}" -eq 0 ]; then echo "/Library/Application Support/$id"; fi
    echo "/Library/Caches/$id"
    echo "/Library/Logs/$id"
    if [ "${keep_settings:-0}" -eq 0 ]; then echo "/Library/Preferences/$id.plist"; fi
    echo "/Library/LaunchAgents/$id.plist"
    echo "/Library/LaunchDaemons/$id.plist"
    echo "/Library/PrivilegedHelperTools/$id"
    echo "/private/var/db/receipts/$id.bom"
    echo "/private/var/db/receipts/$id.plist"
}

# Reject anything that is not plainly a bundle identifier. No slashes, no "..", no spaces,
# no shell metacharacters -- so nothing can escape the roots above.
validate_identifier() {
    case "$1" in
        ""|*[!A-Za-z0-9._-]*) return 1 ;;
        *..*) return 1 ;;
        .*) return 1 ;;
    esac
    return 0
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
                        [ -n "$item" ] || continue
                        direct_child_of "$SYS_CACHES" "$item" || continue
                        remove_logged "$item" || exit 1
                    done
                    ;;
                logs)
                    children "$SYS_LOGS" | while IFS= read -r item; do
                        [ -n "$item" ] || continue
                        direct_child_of "$SYS_LOGS" "$item" || continue
                        remove_logged "$item" || exit 1
                    done
                    ;;
                rotated)
                    rotated_logs | while IFS= read -r item; do
                        [ -n "$item" ] || continue
                        case "$item" in "$VAR_LOG"/*) ;; *) continue ;; esac
                        case "$item" in *"/../"*|*"/./"*) continue ;; esac
                        [ -f "$item" ] || continue
                        remove_logged "$item" || exit 1
                    done
                    ;;
                versions)
                    # Version history for documents. Removing it costs the ability to revert
                    # a file to an older draft; the documents themselves are untouched.
                    if [ -d "$DOC_VERSIONS" ]; then
                        children "$DOC_VERSIONS" | while IFS= read -r item; do
                            [ -n "$item" ] || continue
                            direct_child_of "$DOC_VERSIONS" "$item" || continue
                            remove_logged "$item" || exit 1
                        done
                    fi
                    ;;
                snapshots)
                    # Thinning asks macOS to reclaim space rather than deleting blindly.
                    tmutil thinlocalsnapshots / 21474836480 4 >/dev/null
                    ;;
            esac
        done
        echo "done"
        exit 0
        ;;
    app-traces|app-traces-keep-settings)
        keep_settings=0
        [ "$1" != "app-traces-keep-settings" ] || keep_settings=1
        shift
        [ "$#" -gt 0 ] || { echo "app-traces needs at least one bundle identifier" >&2; exit 64; }
        for id in "$@"; do
            validate_identifier "$id" || { echo "invalid identifier: $id" >&2; exit 64; }
        done
        for id in "$@"; do
            app_trace_paths "$id" | while IFS= read -r path; do
                if [ -e "$path" ]; then echo "$(kb_of "$path")|$path"; fi
            done
        done
        exit 0
        ;;
    app-clean|app-clean-keep-settings)
        keep_settings=0
        [ "$1" != "app-clean-keep-settings" ] || keep_settings=1
        shift
        [ "$#" -gt 0 ] || { echo "app-clean needs at least one bundle identifier" >&2; exit 64; }
        for id in "$@"; do
            validate_identifier "$id" || { echo "invalid identifier: $id" >&2; exit 64; }
        done
        for id in "$@"; do
            app_trace_paths "$id" | while IFS= read -r path; do
                if [ -e "$path" ]; then remove_logged "$path" || exit 1; fi
            done
        done
        echo "done"
        exit 0
        ;;
    *)
        echo "usage: sweep-privileged.sh measure|clean|app-traces|app-clean" >&2
        exit 64
        ;;
esac
