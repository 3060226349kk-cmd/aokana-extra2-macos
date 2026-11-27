#!/bin/zsh
# Rebuild the native parts and refresh an existing test build in place, for quick test iterations.
# The build to install still comes from build_app.sh.
# usage: qa_refresh.zsh <App.app>
set -euo pipefail
P=${0:A:h:h}; APP="$1"; C="$APP/Contents"
"$P/native/build_native.sh" 2>&1 | grep -i -E 'warning|error' || true
cp "$P/build/native/AokanaEXTRA2" "$C/MacOS/"
cp "$P/build/native/libaokana.dylib" "$C/Frameworks/"
cp "$P/build/native/AokanaMac.dll" "$C/Resources/Data/Managed/"
codesign --force --sign - "$C/Frameworks/libaokana.dylib" 2>&1 | grep -v 'replacing existing' || true
codesign --force --deep --sign - "$APP" 2>&1 | grep -v 'replacing existing' || true
codesign --verify --deep --strict "$APP" && echo "signed OK"
