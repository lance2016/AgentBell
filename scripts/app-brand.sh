#!/bin/bash
# User-visible brand only. On a rename, keep the old app basename in this list.
# The two ZIP wrapper names are protocol compatibility, not the installed name.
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
