#!/bin/bash
# Build, sign with Developer ID, notarize and package ChargePeek for release.
#   ./release.sh            build dist/ChargePeek-<version>.zip
#   ./release.sh --publish  also tag v<version> and create a GitHub release with it
#
# Environment:
#   RELEASE_IDENTITY  codesign identity (default: Developer ID Application: Warpgate LLC (NBXJG6586W))
#   NOTARY_PROFILE    notarytool keychain profile (default: hbpl-notary), made once with
#                     `xcrun notarytool store-credentials <name>`
set -euo pipefail
cd "$(dirname "$0")"

RELEASE_IDENTITY="${RELEASE_IDENTITY:-Developer ID Application: Warpgate LLC (NBXJG6586W)}"
NOTARY_PROFILE="${NOTARY_PROFILE:-hbpl-notary}"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)"
APP=build/ChargePeek.app
ZIP="dist/ChargePeek-$VERSION.zip"

if [[ "${1:-}" == --publish ]]; then
    [[ -z "$(git status --porcelain)" ]] || { echo "release: working tree is not clean" >&2; exit 1; }
    [[ "$(git branch --show-current)" == master ]] || { echo "release: publish from master" >&2; exit 1; }
    ! git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null || { echo "release: tag v$VERSION exists" >&2; exit 1; }
fi

CODESIGN_IDENTITY="$RELEASE_IDENTITY" ./build.sh
# Notarization requires the hardened runtime and a secure timestamp.
codesign --force --options runtime --timestamp --sign "$RELEASE_IDENTITY" "$APP"
codesign --verify --strict --verbose=2 "$APP"

mkdir -p dist
rm -f "$ZIP"
ditto -c -k --norsrc --noextattr --keepParent "$APP" "$ZIP"
xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$APP"
spctl --assess --type execute --verbose=2 "$APP"

# Re-zip so the download carries the stapled ticket and opens offline too.
# Extended attributes (local provenance tags and the like) stay out of the zip.
rm -f "$ZIP"
ditto -c -k --norsrc --noextattr --keepParent "$APP" "$ZIP"
(cd dist && shasum -a 256 "$(basename "$ZIP")" > "$(basename "$ZIP").sha256")
echo "Release artifacts:"; ls -l dist/

if [[ "${1:-}" == --publish ]]; then
    git tag -a "v$VERSION" -m "ChargePeek $VERSION"
    git push origin "v$VERSION"
    gh release create "v$VERSION" "$ZIP" "$ZIP.sha256" --title "ChargePeek $VERSION" \
        --notes-file "${RELEASE_NOTES:-/dev/null}" --verify-tag
fi
