#!/bin/bash
# User-visible brand only: the app's name lives here and nowhere else.
#
# DISPLAY_NAME is what people see; DOWNLOAD_NAME is the ASCII name of release downloads.
# The build writes the display name into Info.plist, and the app reads it from there.
#
# To change the icon: put a new 1024 px Resources/AppIcon-1024.png in place and run
# `swift scripts/make-icon.swift`. Commit both files under Resources. The artwork must be
# a centred 824 px square cut to the continuous-corner shape (radius 22.37%), with nothing
# outside it: no glow, no shadow. macOS 26 and later put any other shape, shrunk, on a grey
# plate.
#
# Bundle ID, executable name and support folder are set in scripts/build-app.sh and
# BellPaths; changing them makes installed copies a different app.
DISPLAY_NAME="LUMO"
# ASCII filename for GitHub release downloads; not shown as the app name.
DOWNLOAD_NAME="LUMO"
APP_BASENAME="$DISPLAY_NAME.app"

# A configurable name must never become a path before build/install uses it.
case "$APP_BASENAME" in
  .*|*/*|*:*|*\\*|*[[:cntrl:]]*) printf 'Invalid application basename: %s\n' "$APP_BASENAME" >&2; exit 64 ;;
esac
