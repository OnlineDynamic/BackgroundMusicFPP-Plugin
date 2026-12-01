#!/bin/bash
###########################################################
# Stop Background Music (FPP command)
#
# Returns immediately: FPP waits for command scripts to exit on the thread
# that ran the command (e.g. a PLAYLIST_STARTED preset), so the actual stop
# is handed to a detached worker (#25). Progress goes to the plugin log.
###########################################################

/home/fpp/media/plugins/fpp-plugin-BackgroundMusic/scripts/bg_music_command_worker.sh request stop

exit 0
