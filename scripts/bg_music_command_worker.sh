#!/bin/bash
###############################################################################
# bg_music_command_worker.sh — apply start/stop requests from FPP commands
#
# FPP runs a plugin command's script and waits for it to exit on whatever
# thread ran the command. For a PLAYLIST_STARTED preset that is the thread
# starting the sequence, so a stop that took a second or two made the
# sequence fall behind its media (#25). The command scripts therefore only
# record what they want and launch this worker detached, then return.
#
# Usage:
#   bg_music_command_worker.sh request <start|stop>   (called by commands/*.sh)
#   bg_music_command_worker.sh apply                  (the detached worker)
#
# Requests are "latest wins": each one writes "<seq> <action>" to the
# request file, and a worker holding the lock applies whatever the newest
# request is, unless it has already been applied. So rapid playlist
# transitions settle on the last request, start and stop never overlap,
# and repeated requests cost nothing.
###############################################################################

REQUEST_FILE="/tmp/bg_music_cmd_request"
APPLIED_FILE="/tmp/bg_music_cmd_applied"
LOCK_FILE="/tmp/bg_music_cmd.lock"
LOG_FILE="/home/fpp/media/logs/fpp-plugin-BackgroundMusic.log"
API="http://localhost/api/plugin/fpp-plugin-BackgroundMusic"

log_message() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') - [Command] $1" >> "$LOG_FILE"
}

case "$1" in
    request)
        action="$2"
        case "$action" in
            start|stop) ;;
            *) echo "Usage: $0 request <start|stop>"; exit 1 ;;
        esac
        # Nanosecond timestamp orders requests. Files are world-writable and
        # written in place: fppd runs commands as root, but the script may
        # also be run as fpp, which can't replace root's files in sticky /tmp.
        umask 000
        echo "$(date +%s%N) $action" > "$REQUEST_FILE"
        # Fully detach so FPP's waitpid() returns now
        setsid nohup "$0" apply </dev/null >/dev/null 2>&1 &
        exit 0
        ;;
    apply)
        umask 000
        exec 9>>"$LOCK_FILE"
        if ! flock -w 120 9; then
            log_message "Timed out waiting for previous start/stop to finish"
            exit 1
        fi
        read -r seq action < "$REQUEST_FILE" 2>/dev/null
        [ -z "$seq" ] && exit 0
        applied=$(cat "$APPLIED_FILE" 2>/dev/null)
        # Another worker already applied this (or a newer) request
        [ "$seq" = "$applied" ] && exit 0
        echo "$seq" > "$APPLIED_FILE"

        log_message "Applying ${action} request"
        case "$action" in
            # start-background waits ~5s for the player to come up
            start) endpoint="start-background"; max_time=30 ;;
            stop)  endpoint="stop-background";  max_time=30 ;;
            *) exit 1 ;;
        esac
        response=$(curl -s --connect-timeout 3 --max-time "$max_time" -X POST \
            -H "Content-Type: application/json" "$API/$endpoint")
        status=$(echo "$response" | jq -r '.status // ""' 2>/dev/null)
        if [ "$status" = "OK" ]; then
            log_message "${action} complete"
        else
            message=$(echo "$response" | jq -r '.message // ""' 2>/dev/null)
            log_message "${action} failed: ${message:-no response from API}"
        fi
        ;;
    *)
        echo "Usage: $0 request <start|stop> | apply"
        exit 1
        ;;
esac
