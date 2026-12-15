#!/bin/bash
# Compila MiNotch en release y lo empaqueta como build/MiNotch.app
#
#   ./build.sh            compila y empaqueta
#   ./build.sh install    además lo copia a /Applications y lo abre
set -euo pipefail
cd "$(dirname "$0")"

if ! xcode-select -p >/dev/null 2>&1; then
    echo "Faltan las Command Line Tools. Instálalas con: xcode-select --install" >&2
    exit 1
fi

case "${1:-}" in
    ""|install) ;;
    *) echo "Uso: ./build.sh [install]" >&2; exit 2 ;;
esac

# El icono se genera desde código; solo hace falta regenerarlo si no existe.
[[ -f Support/AppIcon.icns ]] || Support/make-icon.sh

swift build -c release
BIN="$(swift build -c release --show-bin-path)/MiNotch"
BIN_DIR="$(dirname "$BIN")"

APP="build/MiNotch.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN" "$APP/Contents/MacOS/MiNotch"
cp "$BIN_DIR/libNowPlayingAdapter.dylib" "$APP/Contents/Frameworks/"
cp Support/Info.plist "$APP/Contents/Info.plist"
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Firma local: suficiente para usarlo en este Mac y para los permisos que pida el sistema.
codesign --force --sign - "$APP/Contents/Frameworks/libNowPlayingAdapter.dylib"
codesign --force --sign - "$APP"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Support/Info.plist)"
echo "MiNotch $VERSION → $APP"

if [[ "${1:-}" == "install" ]]; then
    DEST="/Applications/MiNotch.app"
    pkill -x MiNotch 2>/dev/null || true
    rm -rf "$DEST"
    cp -R "$APP" "$DEST"
    open "$DEST"
    echo "Instalado en $DEST"
fi
