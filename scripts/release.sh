#!/bin/zsh
# Publishes a SpeedDock release and points the Homebrew tap at it.
#   ./scripts/release.sh
#
# Before running: set the new version in App/Info.plist (CFBundleShortVersionString,
# and raise CFBundleVersion), commit it and push main.
#
# What it does:
#   1. builds build/SpeedDock.app, signed with the "SpeedDock Dev" certificate
#   2. zips it to build/SpeedDock-<version>.zip
#   3. creates the GitHub release v<version> with that zip
#   4. updates Casks/speeddock.rb in Wout-VDWG/homebrew-tap (version and sha256)
#
# Releases are never signed ad-hoc: users' permissions (Accessibility and the
# rest) are tied to the signing certificate, so every release has to use the same
# one, or every update would make users grant them again. Keep a backup of the
# certificate (Keychain Access › export "SpeedDock Dev" as .p12).
set -euo pipefail
cd "${0:A:h}/.."

REPO=Wout-VDWG/SpeedDock
TAP=Wout-VDWG/homebrew-tap
SIGN_ID="${SPEEDDOCK_SIGN_ID:-SpeedDock Dev}"

fail() { print -u2 "release: $1"; exit 1; }

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' App/Info.plist)
TAG="v$VERSION"
ZIP="build/SpeedDock-$VERSION.zip"

# Check everything before building anything.
command -v gh >/dev/null || fail "needs the GitHub CLI (brew install gh)"
gh auth status >/dev/null 2>&1 || fail "not signed in to GitHub (gh auth login)"
security find-identity -p codesigning | grep -q "\"$SIGN_ID\"" \
    || fail "signing certificate \"$SIGN_ID\" not found in the keychain"
[[ "$(git branch --show-current)" == main ]] || fail "not on main"
[[ -z "$(git status --porcelain)" ]] || fail "uncommitted changes"
git fetch -q origin main
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || fail "main isn't pushed (or is behind origin)"
gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1 && fail "release $TAG already exists: raise the version in App/Info.plist"

print "Releasing SpeedDock $VERSION"
SPEEDDOCK_SIGN_ID="$SIGN_ID" ./scripts/build.sh bundle
codesign --verify --strict build/SpeedDock.app

rm -f "$ZIP"
# ditto keeps the bundle's signature and attributes intact, unlike zip.
ditto -c -k --keepParent build/SpeedDock.app "$ZIP"
SHA=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)
print "Zipped $ZIP ($SHA)"

gh release create "$TAG" "$ZIP" --repo "$REPO" --target main \
    --title "SpeedDock $VERSION" --generate-notes

# The tap: a clone in build/ (ignored by git), updated and pushed.
TAP_DIR=build/homebrew-tap
if [[ -d "$TAP_DIR/.git" ]]; then
    git -C "$TAP_DIR" pull -q --ff-only
else
    git clone -q "git@github.com:$TAP.git" "$TAP_DIR"
fi
CASK="$TAP_DIR/Casks/speeddock.rb"
sed -i '' -E "s/^  version \".*\"/  version \"$VERSION\"/; s/^  sha256 \".*\"/  sha256 \"$SHA\"/" "$CASK"
git -C "$TAP_DIR" add Casks/speeddock.rb
git -C "$TAP_DIR" commit -q -m "speeddock $VERSION"
git -C "$TAP_DIR" push -q
print "Done: $TAG is released and the tap installs it."
