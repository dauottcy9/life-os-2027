#!/bin/bash
# Compile the local macOS app and generate its icon from source.
set -euo pipefail
cd "$(dirname "$0")"
if [[ "$(uname -s)" != Darwin ]]; then
    echo "La compilation nécessite macOS." >&2
    exit 1
fi
if [[ ! -s ../index.html ]]; then
    echo "Il manque le fichier index.html à la racine du projet." >&2
    exit 1
fi
if ! xcrun --find swiftc >/dev/null 2>&1; then
    echo "Installe les outils en ligne de commande de Xcode avec xcode-select --install." >&2
    exit 1
fi

target="$(uname -m)-apple-macosx14.0"
export CLANG_MODULE_CACHE_PATH="$PWD/build/cache"
bundle="build/Life OS 2027.app/Contents"
resources="$bundle/Resources"
mkdir -p "$resources" "$bundle/MacOS" build/LifeOS.iconset "$CLANG_MODULE_CACHE_PATH"
plutil -lint Info.plist
xcrun swiftc -target "$target" -swift-version 5 -O icon.swift -o build/drawIcon
build/drawIcon build/LifeOS.iconset
iconutil -c icns build/LifeOS.iconset -o "$resources/LifeOS.icns"
xcrun swiftc -target "$target" -swift-version 5 -O main.swift -o "$bundle/MacOS/LifeOS"
install -m 644 Info.plist "$bundle/Info.plist"
install -m 644 ../index.html "$resources/index.html"
cmp ../index.html "$resources/index.html"
printf 'Application créée dans %s/build/Life OS 2027.app\n' "$PWD"
