#!/bin/sh
# Installs StayOn, or updates the copy you already have:
#   curl -fsSL https://raw.githubusercontent.com/nikola0020/StayOn/main/install.sh | sh
# Given a path, it installs that StayOn.zip instead of downloading the latest release.
set -eu

fail() {
    echo "StayOn was not installed: $1" >&2
    exit 1
}

# It all sits in a function, so a download of this script that gets cut off runs nothing.
main() {
    [ "$(uname)" = Darwin ] || fail "it only runs on a Mac."

    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    zip=${1:-}
    if [ -z "$zip" ]; then
        zip=$tmp/StayOn.zip
        echo "Downloading StayOn..."
        curl -fL --progress-bar -o "$zip" https://github.com/nikola0020/StayOn/releases/latest/download/StayOn.zip ||
            fail "the download didn't work. Check your internet connection and try again."
    fi
    new=$tmp/new/StayOn.app
    { ditto -x -k "$zip" "$tmp/new" && codesign --verify --strict "$new"; } || fail "the download is damaged. Try again."

    needs=$(plutil -extract LSMinimumSystemVersion raw "$new/Contents/Info.plist")
    has=$(sw_vers -productVersion)
    [ "${has%%.*}" -ge "${needs%%.*}" ] || fail "it needs macOS $needs or later, and this Mac has $has."

    # Accounts that aren't allowed to change the shared Applications folder get it in their own.
    folder=/Applications
    [ -w "$folder" ] || folder=$HOME/Applications
    mkdir -p "$folder"
    app=$folder/StayOn.app

    if [ -e "$app" ]; then
        id=$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist" 2>/dev/null) || id=
        [ "$id" = local.stayon ] || fail "there is already a different app called StayOn in $folder."
        # Give the running copy a moment to switch normal sleep back on before the new one starts.
        # The -a also stops it if it is what started this, which is the case for "Update" in its menu.
        if pkill -a -f "^$app/"; then sleep 1; fi
        rm -rf "$app"
    fi
    mv "$new" "$app"
    open "$app"
    echo "Done. StayOn is the coffee cup in your menu bar."
}

main "$@"
