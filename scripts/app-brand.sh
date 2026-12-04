#!/bin/bash
# User-visible brand only: the app's name lives here and nowhere else.
#
# To rename the app:
#   1. Set DISPLAY_NAME (and DOWNLOAD_NAME, the ASCII name of release downloads).
#   2. Add the old name, as "<old>.app", to PREVIOUS_APP_BASENAMES. Installed copies
#      under any listed name are renamed on their next update; scripts/release.sh
#      refuses to publish while a name that shipped is missing here.
#   The build writes both into Info.plist, and the app reads them from there.
#
# To change the icon: edit scripts/draw-app-icon.swift and run
# `swift scripts/draw-app-icon.swift && swift scripts/make-icon.swift`, or put a new
# 1024 px Resources/AppIcon-1024.png in place and run only make-icon. Commit both files
# under Resources. On its first launch the new build asks Finder and Notification
# Center to show the new icon.
#
# Never change: the bundle ID, the executable name, the support folder and the two
# ZIP wrapper names (AgentBell.app, CodeMarten.app). Installed apps and their update
# protocol rely on them; they are compatibility keys, not the name people see.
DISPLAY_NAME="麦麦"
# ASCII filename for GitHub release downloads; not shown as the app name.
DOWNLOAD_NAME="MaiMai"
APP_BASENAME="$DISPLAY_NAME.app"
PREVIOUS_APP_BASENAMES=("AgentBell.app" "CodeMarten.app")

# A configurable name must never become a path before build/install uses it.
for brand_name in "$APP_BASENAME" "${PREVIOUS_APP_BASENAMES[@]}"; do
  case "$brand_name" in
    .*|*/*|*:*|*\\*|*[[:cntrl:]]*) printf 'Invalid application basename: %s\n' "$brand_name" >&2; exit 64 ;;
  esac
  case "$brand_name" in
    ?*.app) ;;
    *) printf 'Invalid application basename: %s\n' "$brand_name" >&2; exit 64 ;;
  esac
done
unset brand_name
