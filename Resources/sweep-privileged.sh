#!/bin/bash
# Sweep's privileged worker.
#
# This is the only thing Sweep ever runs as root. Operations, category keywords and
# bundle identifiers select hardcoded targets. Exclusion paths can only narrow them.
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
# the fixed roots below. A caller can name a bundle identifier, and the reachable set is these
# locations under it.
set -eu

# Exclusions can only narrow the hardcoded operations below.
operation="${1:-}"
[ "$#" -eq 0 ] || shift
exclusions=()
arguments=()
for argument in "$@"; do
    case "$argument" in
        --exclude=*)
            excluded=$(printf '%s' "${argument#--exclude=}" | /usr/bin/base64 -D && printf '.') || exit 64
            excluded="${excluded%.}"
            case "$excluded" in /*) exclusions+=("$excluded") ;; *) exit 64 ;; esac
            ;;
        *) arguments+=("$argument") ;;
    esac
done
set -- "$operation" ${arguments[@]+"${arguments[@]}"}

is_excluded() {
    local candidate protected original candidate_id protected_id current
    original="$1"
    candidate=$(printf '%s' "$1" | /usr/bin/tr '[:upper:]' '[:lower:]'; printf '.')
    candidate="${candidate%.}"
    for protected in ${exclusions[@]+"${exclusions[@]}"}; do
        protected=$(printf '%s' "$protected" | /usr/bin/tr '[:upper:]' '[:lower:]'; printf '.')
        protected="${protected%.}"
        [ "$protected" != / ] || return 0
        case "$candidate/" in "$protected/"*) return 0 ;; esac
        case "$protected/" in "$candidate/"*) return 0 ;; esac
    done
    candidate_id=$(/usr/bin/stat -f '%d:%i' "$original" 2>/dev/null || true)
    for protected in ${exclusions[@]+"${exclusions[@]}"}; do
        protected_id=$(/usr/bin/stat -f '%d:%i' "$protected" 2>/dev/null || true)
        current="$original"
        while [ -n "$protected_id" ] && [ -n "$current" ]; do
            [ "$(/usr/bin/stat -f '%d:%i' "$current" 2>/dev/null || true)" != "$protected_id" ] || return 0
            current="${current%/*}"
        done
        current="$protected"
        while [ -n "$candidate_id" ] && [ -n "$current" ]; do
            [ "$(/usr/bin/stat -f '%d:%i' "$current" 2>/dev/null || true)" != "$candidate_id" ] || return 0
            current="${current%/*}"
        done
    done
    return 1
}

SYS_CACHES="/Library/Caches"
SYS_LOGS="/Library/Logs"
VAR_LOG="/private/var/log"
DOC_VERSIONS="/.DocumentRevisions-V100"

# Children of a directory, one level down only, never the directory itself.
children() {
    [ -d "$1" ] || return 0
    find "$1" -mindepth 1 -maxdepth 1 -print0 2>/dev/null || true
}

# Rotated logs only. Active .log files are left alone so logging keeps working.
rotated_logs() {
    [ -d "$VAR_LOG" ] || return 0
    find "$VAR_LOG" -type f \( -name '*.gz' -o -name '*.bz2' -o -name '*.[0-9]' \) -print0 2>/dev/null || true
}

kb_of() {
    [ -e "$1" ] || { echo 0; return 0; }
    du -sk -- "$1" 2>/dev/null | awk 'NR == 1 { print $1; exit }' || echo 0
}

sum_kb() {
    total=0
    while IFS= read -r -d '' item; do
        [ -n "$item" ] || continue
        size=$(kb_of "$item")
        case "$size" in ''|*[!0-9]*) return 1 ;; esac
        total=$((total + size))
    done
    echo "$total"
}

# Even a NUL-delimited path must sit directly inside the expected folder.
direct_child_of() {
    case "$2" in *"/../"*|*"/.."|*"/./"*) return 1 ;; esac
    [ "$(dirname -- "$2")" = "$1" ] && { [ -e "$2" ] || [ -L "$2" ]; }
}

# A held working directory prevents an ancestor swap from redirecting the move.
# Erasure happens only after identity validation inside a private staging directory.
remove_logged() (
    logged_path="$1"
    logged_encoded=$(printf '%s' "$logged_path" | /usr/bin/base64 | tr -d '\n')
    is_excluded "$logged_path" && { printf 'skipped=0|%s\n' "$logged_encoded"; return 0; }
    parent="${logged_path%/*}"
    name="${logged_path##*/}"
    [ -n "$name" ] && [ "$name" != . ] && [ "$name" != .. ] || return 1
    cd -P -- "$parent" || return 1
    physical=$(/bin/pwd -P; printf '.')
    physical="${physical%$'\n'.}"
    [ "$physical" = "$parent" ] || { printf 'failed=0|%s\n' "$logged_encoded"; return 1; }
    before=$(/usr/bin/stat -f '%d:%i:%m:%z:%p' -- "$name") || return 1
    logged_kb=$(kb_of "$name")
    case "$logged_kb" in ''|*[!0-9]*) printf 'failed=0|%s\n' "$logged_encoded"; return 1 ;; esac
    if [ "$(/usr/bin/id -u)" -eq 0 ]; then
        holding=$(/usr/bin/mktemp -d /private/var/root/sweep.XXXXXXXX) || return 1
    else
        holding=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/sweep.XXXXXXXX") || return 1
    fi
    if [ "${before%%:*}" != "$(/usr/bin/stat -f '%d' "$holding")" ]; then
        /bin/rmdir "$holding"
        printf 'failed=0|%s\n' "$logged_encoded"
        return 1
    fi
    /bin/mv -- "$name" "$holding/item" || { /bin/rmdir "$holding"; return 1; }
    if [ "$(/usr/bin/stat -f '%d:%i:%m:%z:%p' "$holding/item")" = "$before" ] && stop_job "$logged_path" "$holding/item" && rm -rf -- "$holding/item"; then
        /bin/rmdir "$holding"
        printf 'removed=%s|%s\n' "$logged_kb" "$logged_encoded"
    else
        # A shell move cannot exclusively restore a directory. Keep it here on failure
        # rather than risk nesting it inside a concurrently created destination.
        if [ -e "$holding/item" ] || [ -L "$holding/item" ]; then
            recovery=$(printf '%s' "$holding/item" | /usr/bin/base64 | tr -d '\n')
            printf 'failed=0|%s|%s\n' "$logged_encoded" "$recovery"
        else
            /bin/rmdir "$holding" 2>/dev/null || true
            printf 'failed=0|%s\n' "$logged_encoded"
        fi
        return 1
    fi
)

stop_job() {
    local label domain detail
    case "$1" in
        /Library/LaunchAgents/*) domain="gui/$(/usr/bin/stat -f '%u' /dev/console)" ;;
        /Library/LaunchDaemons/*) domain=system ;;
        *) return 0 ;;
    esac
    label=$(/usr/bin/plutil -extract Label raw -o - "$2") || return 1
    validate_identifier "$label" || return 1
    case "$label" in "$id"|"$id".*|"$id"-*) ;; *) return 1 ;; esac
    if detail=$(/bin/launchctl print "$domain/$label" 2>&1); then
        /bin/launchctl bootout "$domain/$label"
    else
        case "$detail" in *'Could not find service'*) return 0 ;; *) return 1 ;; esac
    fi
}

valid_rotated_log() {
    case "$1" in "$VAR_LOG"/*) ;; *) return 1 ;; esac
    case "$1" in *"/../"*|*"/./"*) return 1 ;; esac
    case "${1##*/}" in *.gz|*.bz2|*.[0-9]) ;; *) return 1 ;; esac
    [ -f "$1" ] && [ ! -L "$1" ]
}

# Every system location keyed by bundle identifier. Nothing here is user-supplied.
app_trace_paths() {
    id="$1"
    if [ "${keep_settings:-0}" -eq 0 ]; then printf '%s\0' "/Library/Application Support/$id"; fi
    printf '%s\0' "/Library/Caches/$id"
    printf '%s\0' "/Library/Logs/$id"
    if [ "${keep_settings:-0}" -eq 0 ]; then printf '%s\0' "/Library/Preferences/$id.plist"; fi
    printf '%s\0' "/Library/LaunchAgents/$id.plist"
    printf '%s\0' "/Library/LaunchDaemons/$id.plist"
    printf '%s\0' "/Library/PrivilegedHelperTools/$id"
    printf '%s\0' "/private/var/db/receipts/$id.bom"
    printf '%s\0' "/private/var/db/receipts/$id.plist"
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
                    children "$SYS_CACHES" | while IFS= read -r -d '' item; do
                        [ -n "$item" ] || continue
                        direct_child_of "$SYS_CACHES" "$item" || continue
                        remove_logged "$item" || exit 1
                    done
                    ;;
                logs)
                    children "$SYS_LOGS" | while IFS= read -r -d '' item; do
                        [ -n "$item" ] || continue
                        direct_child_of "$SYS_LOGS" "$item" || continue
                        remove_logged "$item" || exit 1
                    done
                    ;;
                rotated)
                    rotated_logs | while IFS= read -r -d '' item; do
                        [ -n "$item" ] || continue
                        valid_rotated_log "$item" || continue
                        remove_logged "$item" || exit 1
                    done
                    ;;
                versions)
                    # Version history for documents. Removing it costs the ability to revert
                    # a file to an older draft; the documents themselves are untouched.
                    if [ -d "$DOC_VERSIONS" ]; then
                        children "$DOC_VERSIONS" | while IFS= read -r -d '' item; do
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
            app_trace_paths "$id" | while IFS= read -r -d '' path; do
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
            app_trace_paths "$id" | while IFS= read -r -d '' path; do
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
