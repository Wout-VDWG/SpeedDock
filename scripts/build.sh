#!/bin/zsh
# Builds SpeedDock and installs it to /Applications/SpeedDock.app.
#   ./scripts/build.sh          build and install
#   ./scripts/build.sh run      ... and (re)launch it
#   ./scripts/build.sh debug    ... with test hooks, and relaunch it with logging to build/debug.log
#   ./scripts/build.sh bundle   only build build/SpeedDock.app; don't install (used by release.sh)
#
# The app is installed (not run from build/) so the login item always points at a
# bundle that exists, and always at the latest build.
#
# Signing: macOS ties the Accessibility permission to the app's signature. An
# ad-hoc signature changes on every build (so the permission would need
# re-granting each time); a certificate keeps it stable. The script uses the
# self-signed "SpeedDock Dev" certificate from your keychain when it exists,
# SPEEDDOCK_SIGN_ID when set, and ad-hoc signing otherwise.
set -euo pipefail
cd "${0:A:h}/.."

if [[ -z "${SPEEDDOCK_SIGN_ID:-}" ]] && security find-identity -p codesigning 2>/dev/null | grep -q '"SpeedDock Dev"'; then
    SPEEDDOCK_SIGN_ID="SpeedDock Dev"
fi

# `debug` also compiles in the test hooks (see DebugHooks.swift); other builds leave them out.
if [[ "${1:-}" == "debug" ]]; then
    swift build -c release -Xswiftc -DSPEEDDOCK_TEST_HOOKS
else
    swift build -c release
fi

BUILT=build/SpeedDock.app
rm -rf "$BUILT"
mkdir -p "$BUILT/Contents/MacOS"
cp .build/release/SpeedDock "$BUILT/Contents/MacOS/SpeedDock"
cp App/Info.plist "$BUILT/Contents/Info.plist"
codesign --force --sign "${SPEEDDOCK_SIGN_ID:--}" "$BUILT"
if [[ "${1:-}" == "bundle" ]]; then exit 0; fi

APP=/Applications/SpeedDock.app
if [[ "${1:-}" == "run" || "${1:-}" == "debug" ]]; then
    pkill -x SpeedDock 2>/dev/null || true
fi
# Replace the installed copy in one step, so a login launch never sees half an app.
rm -rf "$APP.new"
ditto "$BUILT" "$APP.new"
rm -rf "$APP"
mv "$APP.new" "$APP"
echo "Installed $APP"

case "${1:-}" in
    run)
        open "$APP"
        ;;
    debug)
        : > build/debug.log
        open --env SPEEDDOCK_DEBUG=1 --stderr "$PWD/build/debug.log" "$APP"
        echo "Logging to build/debug.log"
        ;;
esac
