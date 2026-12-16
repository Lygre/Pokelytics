#!/bin/sh
set -eu
[ "${CI_XCODEBUILD_ACTION:-}" = archive ] || exit 0
cd "$(dirname "$0")"
exec /usr/bin/python3 -I cloudflight_guard.py post
