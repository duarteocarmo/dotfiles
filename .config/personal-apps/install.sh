#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
mkdir -p "$HOME/Applications"
swiftc -parse-as-library -D ICON_BUILDER Icons.swift -o "$build/icons"

install_app() {
    local name=$1 id="com.duarteocarmo.${1// /}" app="$build/$1.app" dest="$HOME/Applications/$1.app"
    shift
    if [[ -e "$dest" && $(plutil -extract CFBundleIdentifier raw "$dest/Contents/Info.plist") != "$id" ]]; then
        echo "Refusing to replace unrelated app: $dest" >&2
        exit 1
    fi
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$build/$name.iconset"
    "$build/icons" "$name" "$build/$name.iconset"
    iconutil -c icns "$build/$name.iconset" -o "$app/Contents/Resources/AppIcon.icns"
    swiftc -O -swift-version 5 -target "$(uname -m)-apple-macosx14.0" Menu.swift Icons.swift "$@" -o "$app/Contents/MacOS/$name"
    local plist="$app/Contents/Info.plist"
    plutil -create xml1 "$plist"
    plutil -insert CFBundleIdentifier -string "$id" "$plist"
    plutil -insert CFBundleExecutable -string "$name" "$plist"
    plutil -insert CFBundleName -string "$name" "$plist"
    plutil -insert CFBundlePackageType -string APPL "$plist"
    plutil -insert CFBundleVersion -string 1 "$plist"
    plutil -insert LSMinimumSystemVersion -string 14.0 "$plist"
    plutil -insert LSUIElement -bool YES "$plist"
    plutil -insert CFBundleIconFile -string AppIcon.icns "$plist"
    if [[ $name == SpotiSkip ]]; then
        plutil -insert NSAppleEventsUsageDescription -string 'SpotiSkip reads the current song and controls playback in Spotify.' "$plist"
    else
        cp Logos/* "$app/Contents/Resources/"
    fi
    codesign --force --sign - "$app"
    codesign --verify --strict "$app"
    local backup
    backup=$(mktemp -d "$HOME/Applications/.$name.XXXXXX")
    if [[ -e "$dest" ]]; then mv "$dest" "$backup/$name.app"; fi
    if ! mv "$app" "$dest"; then
        if [[ -e "$backup/$name.app" ]]; then mv "$backup/$name.app" "$dest"; fi
        exit 1
    fi
    rm -rf "$backup"
    echo "Installed $dest"
}

case ${1:-all} in
    all|SpotiSkip) install_app SpotiSkip -D SPOTISKIP SpotiSkip.swift ;;
    "Atuin Menu") ;;
    *) echo 'Usage: install.sh [SpotiSkip|"Atuin Menu"]' >&2; exit 1 ;;
esac
if [[ ${1:-all} != SpotiSkip ]]; then
    install_app "Atuin Menu" Activity.swift AtuinMenu.swift
fi
