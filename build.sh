#!/bin/sh
# Builds StayOn.zip from source, then installs it.
# "./build.sh zip" stops after making the zip, which is the file attached to each GitHub release.
set -e
cd "$(dirname "$0")"

build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
contents="$build/StayOn.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp Info.plist "$contents"
cp AppIcon.icns LICENSE THIRD-PARTY-NOTICES.txt "$contents/Resources"

# One app for both Apple Silicon and Intel.
macos=$(plutil -extract LSMinimumSystemVersion raw Info.plist)
for cpu in arm64 x86_64; do
    xcrun swiftc -O -target "$cpu-apple-macos$macos" -o "$build/$cpu" Power.swift main.swift
done
lipo -create "$build/arm64" "$build/x86_64" -output "$contents/MacOS/StayOn"
codesign --force --sign - "$build/StayOn.app"

rm -f StayOn.zip
ditto -c -k --norsrc --keepParent "$build/StayOn.app" StayOn.zip
if [ "$1" != zip ]; then ./install.sh StayOn.zip; fi
