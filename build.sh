#!/bin/bash
# Build ChargePeek.app as a universal (Apple Silicon + Intel) binary.
# `./build.sh install` also copies it to ~/Applications and launches it.
#
# Signing: set CODESIGN_IDENTITY to choose a certificate. By default the script uses an
# "Apple Development" certificate if you have one, and ad-hoc signing otherwise. With
# ad-hoc signing macOS forgets the app's Bluetooth and Input Monitoring permissions on
# every rebuild; a real certificate keeps them.
set -euo pipefail
cd "$(dirname "$0")"
APP=build/ChargePeek.app
MIN_MACOS=13.0

rm -rf "$APP" build/obj
mkdir -p "$APP/Contents/MacOS" build/obj
for arch in arm64 x86_64; do
    swiftc -O -target "$arch-apple-macos$MIN_MACOS" Sources/*.swift -o "build/obj/ChargePeek-$arch"
done
lipo -create build/obj/ChargePeek-arm64 build/obj/ChargePeek-x86_64 -output "$APP/Contents/MacOS/ChargePeek"
cp Info.plist "$APP/Contents/"

if [[ -z "${CODESIGN_IDENTITY:-}" ]]; then
    if security find-identity -v -p codesigning 2>/dev/null | grep -q '"Apple Development'; then
        CODESIGN_IDENTITY="Apple Development"
    else
        CODESIGN_IDENTITY="-"
    fi
fi
codesign --force --sign "$CODESIGN_IDENTITY" "$APP"
echo "Built $APP (signed with: $CODESIGN_IDENTITY)"

if [[ "${1:-}" == install ]]; then
    pkill -x ChargePeek 2>/dev/null && sleep 1 || true
    rm -rf ~/Applications/ChargePeek.app
    cp -R "$APP" ~/Applications/
    open ~/Applications/ChargePeek.app
    echo "Installed to ~/Applications/ChargePeek.app"
fi
