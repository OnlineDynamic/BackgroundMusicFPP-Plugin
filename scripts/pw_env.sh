#!/bin/bash
###############################################################################
# pw_env.sh — Common PipeWire/GStreamer environment for FPP 10
#
# Source this file from any plugin script that needs to interact with
# PipeWire or launch GStreamer pipelines:
#   . "$(dirname "$0")/pw_env.sh"
###############################################################################

# FPP 10 PipeWire runs system-wide — use its socket
export PIPEWIRE_REMOTE=/run/pipewire-fpp/pipewire-0
export PIPEWIRE_RUNTIME_DIR=/run/pipewire-fpp
export XDG_RUNTIME_DIR=/run/pipewire-fpp

# Common paths
PLUGIN_DIR="/home/fpp/media/plugins/fpp-plugin-BackgroundMusic"
PLUGIN_CONFIG="/home/fpp/media/config/plugin.fpp-plugin-BackgroundMusic"
LOG_FILE="/home/fpp/media/logs/fpp-plugin-BackgroundMusic.log"

# PID / state files
PID_FILE="/tmp/background_music_player.pid"
GST_PID_FILE="/tmp/bgmusic_gst.pid"
GST_NEXT_PID_FILE="/tmp/bgmusic_gst_next.pid"
STATE_FILE="/tmp/bg_music_state.txt"
STATUS_FILE="/tmp/bg_music_status.txt"
VOLUME_FILE="/tmp/bgmusic_volume.txt"

###############################################################################
# Logging
###############################################################################
log_message() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') - $1" | tee -a "$LOG_FILE"
}

###############################################################################
# Bounded polling helper — used by lifecycle hooks to wait on a real
# condition (socket, API, PID) instead of a flat unconditional sleep.
# Usage: wait_for <max_seconds> <command...>
###############################################################################
wait_for() {
    local max_seconds="$1"; shift
    local waited=0
    while [ "$waited" -lt "$max_seconds" ]; do
        "$@" && return 0
        waited=$((waited + 1))
        [ "$waited" -lt "$max_seconds" ] && sleep 1
    done
    "$@"
}

###############################################################################
# GStreamer pipeline launchers
#
# All plugin audio goes through bgmusic_gst so every pipeline is built the
# same way. Two things matter on low-power hosts (PocketBeagle 2, BBB) (#24):
#
#  * No forced sample rate. We used to pin "audio/x-raw,rate=48000", which
#    made GStreamer resample 44.1k files to 48k only for PipeWire to resample
#    them straight back when the graph runs at 44.1k (FPP's usual rate).
#    pipewiresink now negotiates the file's native rate and PipeWire does at
#    most one conversion.
#  * Optional extra buffering (AudioBufferSize setting, frames; 0 = off).
#    Adds a queue before the sink and requests a larger PipeWire quantum
#    via node.latency, trading a little latency for headroom against xruns.
###############################################################################

# Requested node latency in frames (0 = PipeWire default)
bgmusic_buffer_frames() {
    local frames
    frames=$(get_plugin_setting "AudioBufferSize" "0")
    case "$frames" in
        ''|*[!0-9]*) frames=0 ;;
    esac
    echo "$frames"
}

# Run a GStreamer pipeline from a source element to the plugin's sink.
# Usage: bgmusic_gst <node_name> <source element and its properties...> &
#   e.g. bgmusic_gst bgmusic_main filesrc location="$file" &
# The function execs gst-launch-1.0, so it MUST be run in the background (&)
# or a subshell. That way $! is the gst-launch PID itself, which the pause /
# skip / stop code signals directly.
bgmusic_gst() {
    local node_name="$1"; shift
    local props="props,node.name=$node_name,media.class=Stream/Output/Audio,application.name=BGMusic-Plugin"
    local frames
    local -a buffer=()
    frames=$(bgmusic_buffer_frames)
    if [ "$frames" -gt 0 ]; then
        props="$props,node.latency=(string)$frames/48000"
        buffer=(! queue max-size-time=1000000000 max-size-buffers=0 max-size-bytes=0)
    fi
    exec gst-launch-1.0 -q \
        "$@" \
        ! decodebin \
        ! audioconvert \
        ! audioresample \
        "${buffer[@]}" \
        ! pipewiresink target-object="$BGMUSIC_SINK" stream-properties="$props"
}

# Play a local file through the plugin's PipeWire sink
# Usage: gst_play_file <file> [node_name]
gst_play_file() {
    ( bgmusic_gst "${2:-bgmusic_main}" filesrc location="$1" )
}

# Play an internet stream through the plugin's PipeWire sink
# Usage: gst_play_stream <url> [node_name]
gst_play_stream() {
    ( bgmusic_gst "${2:-bgmusic_main}" souphttpsrc location="$1" )
}

###############################################################################
# PipeWire node helpers
###############################################################################

# Find a PipeWire node ID by node.name
# Usage: find_bgmusic_node [node_name]
find_bgmusic_node() {
    local name="${1:-bgmusic_main}"
    pw-dump 2>/dev/null | jq -r \
        --arg name "$name" \
        '.[] | select(.type == "PipeWire:Interface:Node")
             | select(.info.props["node.name"]? == $name)
             | .id' | tail -1
}

# Find the combine-stream sink node ID
find_bgmusic_sink() {
    pw-dump 2>/dev/null | jq -r \
        --arg name "$BGMUSIC_SINK" \
        '.[] | select(.type == "PipeWire:Interface:Node")
             | select(.info.props["node.name"]? == $name)
             | .id' | tail -1
}

# Set volume on a PipeWire node (percentage 0-100)
# Usage: set_node_volume <node_id> <volume_pct>
set_node_volume() {
    local node_id="$1"
    local volume_pct="$2"
    local vol_float
    vol_float=$(awk "BEGIN {printf \"%.4f\", $volume_pct / 100.0}")
    wpctl set-volume "$node_id" "$vol_float"
}

# Get volume of a PipeWire node (returns percentage 0-100)
# Usage: get_node_volume <node_id>
get_node_volume() {
    local node_id="$1"
    local vol_str
    vol_str=$(wpctl get-volume "$node_id" 2>/dev/null | awk '{print $2}')
    if [ -n "$vol_str" ]; then
        awk "BEGIN {printf \"%.0f\", $vol_str * 100}"
    else
        echo "0"
    fi
}

###############################################################################
# Config helpers
###############################################################################

# Read a value from the plugin config file, stripping quotes
# Usage: get_plugin_setting <key> [default]
get_plugin_setting() {
    local key="$1"
    local default="$2"
    local value=""
    if [ -f "$PLUGIN_CONFIG" ]; then
        value=$(grep "^${key}=" "$PLUGIN_CONFIG" | cut -d'=' -f2- | tr -d '\r')
        # Strip surrounding quotes
        value="${value%\"}"
        value="${value#\"}"
    fi
    echo "${value:-$default}"
}

###############################################################################
# TTS lead-in silence (fix #18)
#
# A PSA is played by handing the file to a brand new GStreamer -> pipewiresink
# stream. That stream takes roughly a second to be created, routed and linked
# to the sink (play_announcement.sh has to sleep 0.8s before the node even
# exists to set its volume). The pipeline is already PLAYING against the
# PipeWire clock during that window, so buffers rendered before the link is up
# are late and get dropped.
#
# Most recorded announcements start with a bit of room tone, so the loss goes
# unnoticed. Piper/ElevenLabs output starts speaking at sample 0, so the first
# word or two disappeared. Padding the front of every TTS clip with silence
# gives the stream something disposable to lose.
###############################################################################

# Lead-in duration in milliseconds. Configurable via the TTSLeadInMs plugin
# setting; 0 disables padding entirely.
tts_leadin_ms() {
    local ms
    ms=$(get_plugin_setting "TTSLeadInMs" "1000")
    case "$ms" in
        ''|*[!0-9]*) ms=1000 ;;
    esac
    echo "$ms"
}

# Emit the ffmpeg filter arguments for a lead-in, or nothing when disabled.
# Usage: ffmpeg -i in.wav $(tts_leadin_filter "$MS") ... out.mp3
tts_leadin_filter() {
    local ms="$1"
    if [ -z "$ms" ] || [ "$ms" = "0" ]; then
        return 0
    fi
    echo "-af adelay=${ms}:all=1"
}

###############################################################################
# PipeWire sink target — resolve from plugin setting, fall back to FPP default
###############################################################################
_cfg_sink=$(get_plugin_setting "PipeWireInputGroup" "")
if [ -z "$_cfg_sink" ] || [ "$_cfg_sink" = "default" ]; then
    # Use FPP's own PipeWireSinkName from /home/fpp/media/settings
    _cfg_sink=$(grep "^PipeWireSinkName " /home/fpp/media/settings 2>/dev/null \
        | head -1 | sed 's/.*= *"\?\([^"]*\)"\?/\1/')
fi
BGMUSIC_SINK="${_cfg_sink:-fpp_input_input_group_1}"
unset _cfg_sink

###############################################################################
# Process helpers
###############################################################################

# Kill all GStreamer pipelines launched by this plugin
kill_bgmusic_gst() {
    local pids=""
    for pidfile in "$GST_PID_FILE" "$GST_NEXT_PID_FILE"; do
        if [ -f "$pidfile" ]; then
            local pid
            pid=$(cat "$pidfile" 2>/dev/null)
            if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
                kill "$pid" 2>/dev/null
                pids="$pids $pid"
            fi
            rm -f "$pidfile"
        fi
    done
    # Also kill any orphaned gst-launch processes with our node names
    # Fix #17: only kill music nodes, not PSA (PSA handled separately)
    pkill -f "node.name=bgmusic_main" 2>/dev/null || true
    pkill -f "node.name=bgmusic_crossfade" 2>/dev/null || true
    if [ -n "$pids" ]; then
        sleep 0.3
        for pid in $pids; do
            kill -9 "$pid" 2>/dev/null || true
        done
    fi
}
