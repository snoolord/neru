#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
dev_binary="$repo_root/bin/neru"
dev_app="$repo_root/build/Neru.app"
dev_app_binary="$dev_app/Contents/MacOS/neru"
service_label="com.y3owk1n.neru"

usage() {
    cat >&2 <<EOF
usage: $0 [daemon|app|watch-daemon|watch-app]

  daemon        Build and launch ./bin/neru after checking for existing instances
  app           Build and open build/Neru.app after checking for existing instances
  watch-daemon  Rebuild and restart the dev daemon when source files change
  watch-app     Rebuild and reopen build/Neru.app when source files change
EOF
}

prompt_yes_no() {
    local prompt="$1"

    if [ "${NERU_DEV_CLOSE_EXISTING:-}" = "1" ]; then
        return 0
    fi

    if [ ! -r /dev/tty ]; then
        echo "error: another Neru instance is running, but no TTY is available for confirmation" >&2
        echo "Set NERU_DEV_CLOSE_EXISTING=1 to allow dev commands to stop existing instances." >&2
        return 1
    fi

    local answer
    printf "%s [y/N] " "$prompt" > /dev/tty
    read -r answer < /dev/tty

    case "$answer" in
        y | Y | yes | YES) return 0 ;;
        *) return 1 ;;
    esac
}

require_entr() {
    if ! command -v entr >/dev/null 2>&1; then
        echo "error: dev watch requires entr. Install it with: brew install entr" >&2
        exit 1
    fi
}

watch_files() {
    find "$repo_root/cmd" "$repo_root/internal" "$repo_root/resources" "$repo_root/scripts" \
        -type f \
        \( -name '*.go' -o -name '*.m' -o -name '*.h' -o -name '*.plist' -o -name '*.icns' -o -name '*.sh' \) \
        -print
    printf '%s\n' "$repo_root/justfile"
}

neru_pids() {
    pgrep -x neru 2>/dev/null || true
}

command_for_pid() {
    ps -p "$1" -o command= 2>/dev/null || true
}

is_workspace_dev_command() {
    local command="$1"

    case "$command" in
        "$dev_binary"* | "$dev_app_binary"*) return 0 ;;
        *) return 1 ;;
    esac
}

print_running_instances() {
    local pid command kind

    echo "Neru instance(s) are already running:"
    while IFS= read -r pid; do
        [ -n "$pid" ] || continue
        command="$(command_for_pid "$pid")"
        if is_workspace_dev_command "$command"; then
            kind="dev"
        else
            kind="other"
        fi
        printf '  pid=%s [%s] %s\n' "$pid" "$kind" "$command"
    done
}

stop_launchd_service_if_loaded() {
    if [ "$(uname -s)" != "Darwin" ]; then
        return 0
    fi

    if ! launchctl list "$service_label" >/dev/null 2>&1; then
        return 0
    fi

    if prompt_yes_no "A Neru launchd service is loaded. Stop it before starting the dev instance?"; then
        "$dev_binary" services stop >/dev/null 2>&1 || launchctl stop "$service_label" >/dev/null 2>&1 || true
    else
        echo "Aborted: keeping existing Neru launchd service running." >&2
        exit 1
    fi
}

stop_running_instances() {
    local pids pid command has_other=false
    pids="$(neru_pids)"

    if [ -z "$pids" ]; then
        return 0
    fi

    print_running_instances <<< "$pids"

    while IFS= read -r pid; do
        [ -n "$pid" ] || continue
        command="$(command_for_pid "$pid")"
        if ! is_workspace_dev_command "$command"; then
            has_other=true
            break
        fi
    done <<< "$pids"

    if [ "$has_other" = true ]; then
        if ! prompt_yes_no "Another Neru instance is open. Close it so the dev instance can launch?"; then
            echo "Aborted: keeping existing Neru instance running." >&2
            exit 1
        fi
    else
        echo "Stopping existing Neru dev instance from this checkout..."
    fi

    while IFS= read -r pid; do
        [ -n "$pid" ] || continue
        kill "$pid" 2>/dev/null || true
    done <<< "$pids"

    for _ in 1 2 3 4 5; do
        if [ -z "$(neru_pids)" ]; then
            return 0
        fi
        sleep 1
    done

    echo "error: Neru did not exit after SIGTERM; stop it manually and retry." >&2
    exit 1
}

ensure_dev_can_launch() {
    stop_launchd_service_if_loaded
    stop_running_instances
}

run_daemon() {
    cd "$repo_root"
    just build
    ensure_dev_can_launch
    exec "$dev_binary" launch
}

run_app() {
    if [ "$(uname -s)" != "Darwin" ]; then
        echo "error: app dev target is only supported on macOS" >&2
        exit 1
    fi

    cd "$repo_root"
    just bundle
    ensure_dev_can_launch
    exec open -W "$dev_app"
}

watch_daemon() {
    require_entr
    echo "Watching source files; rebuilding and restarting ./bin/neru launch..."
    watch_files | sort | entr -r "$0" daemon
}

watch_app() {
    require_entr
    echo "Watching source files; rebuilding and reopening build/Neru.app..."
    watch_files | sort | entr -r "$0" app
}

case "${1:-}" in
    daemon) run_daemon ;;
    app) run_app ;;
    watch-daemon) watch_daemon ;;
    watch-app) watch_app ;;
    -h | --help | help) usage ;;
    *) usage; exit 1 ;;
esac
