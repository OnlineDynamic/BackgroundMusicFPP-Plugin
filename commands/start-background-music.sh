#!/bin/bash
###########################################################
# Start Background Music (FPP command)
#
# Returns immediately: FPP waits for command scripts to exit on the thread
# that ran the command (e.g. a PLAYLIST_STOPPED preset), and starting takes
# ~5s, so the actual start is handed to a detached worker (#25). Progress
# goes to the plugin log.
###########################################################

/home/fpp/media/plugins/fpp-plugin-BackgroundMusic/scripts/bg_music_command_worker.sh request start

exit 0
