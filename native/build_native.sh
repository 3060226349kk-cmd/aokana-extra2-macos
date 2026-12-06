#!/bin/zsh
# Build the port's native and managed pieces into build/native.
set -euo pipefail
P="${0:A:h:h}"; N="$P/native"; D="$P/build/deps"; O="$P/build/native"; V="$P/vendor/unity-2021.3.15f1"
MCS="${MCS:-$(command -v mcs || true)}"   # build-time only: brew install mono
[[ -x "$MCS" ]] || { echo "mcs not found (brew install mono)"; exit 1; }
GAME_MANAGED="${GAME_MANAGED:-${GAME:-$HOME/Projects/Gal/Aokana-EXTRA2/game}/AokanaEXTRA2_Data/Managed}"
[[ -f "$GAME_MANAGED/Assembly-CSharp-firstpass.dll" ]] || { echo "game assemblies not found: $GAME_MANAGED (set GAME=/path/to/the game folder)"; exit 1; }
[[ -f "$V/UnityPlayer.app/Contents/Frameworks/UnityPlayer.dylib" ]] || { echo "Unity runtime missing: run tools/stage_unity_runtime.sh"; exit 1; }
[[ -f "$D/lib/libopus.a" && -f "$D/lib/libwebp.a" ]] || "$N/build_deps.sh"
mkdir -p "$O"
CF=(-arch arm64 -mmacosx-version-min=13.0 -O2 -Wall -Wextra -Wno-unused-parameter -Werror)

# platform library: aokanaproc + user32/kernel32/comdlg32 + gdiplus subset + dataPath redirect
clang "${CF[@]}" -fobjc-arc -fvisibility=hidden -dynamiclib -I"$D/include" -I"$D/include/opus" \
  -install_name @rpath/libaokana.dylib -o "$O/libaokana.dylib" "$N/aokana_native.m" \
  "$D/lib/libopusfile.a" "$D/lib/libopus.a" "$D/lib/libogg.a" "$D/lib/libwebp.a" "$D/lib/libsharpyuv.a" \
  -framework AppKit -framework ImageIO -framework Accelerate -framework UniformTypeIdentifiers -framework CoreGraphics

# steam_api stub generated from the game's Steamworks.NET declarations
uv run --no-project --quiet --with dnfile python -I "$N/gen_steam_stub.py" "$GAME_MANAGED/Assembly-CSharp-firstpass.dll" "$O/steam_api_stub.c"
clang "${CF[@]}" -Wno-unused-variable -fvisibility=hidden -dynamiclib -install_name @rpath/libsteam_api.dylib \
  -o "$O/libsteam_api.dylib" "$O/steam_api_stub.c"

# launcher (CFBundleExecutable) linked against Unity's player library
LAUNCHER_CF=("${CF[@]}")
if [[ "${AOKANA_ENABLE_TEST_ACTIONS:-0}" == "1" ]]; then
  LAUNCHER_CF+=(-DAOKANA_ENABLE_TEST_ACTIONS=1)
fi
clang "${LAUNCHER_CF[@]}" -fobjc-arc -o "$O/AokanaEXTRA2" "$N/launcher.m" "$V/UnityPlayer.app/Contents/Frameworks/UnityPlayer.dylib" -framework AppKit

# bootstrap assembly, compiled against the macOS class library, Unity's Mac engine modules and the game's TextMeshPro
"$MCS" -nologo -target:library -optimize+ -warnaserror+ -nostdlib -out:"$O/AokanaMac.dll" \
  -r:"$V/unityjit-macos/mscorlib.dll" -r:"$V/unityjit-macos/System.dll" -r:"$V/unityjit-macos/System.Core.dll" \
  -r:"$V/Managed/UnityEngine.CoreModule.dll" -r:"$V/Managed/UnityEngine.AssetBundleModule.dll" \
  -r:"$V/Managed/UnityEngine.AudioModule.dll" -r:"$V/Managed/UnityEngine.IMGUIModule.dll" \
  -r:"$V/Managed/UnityEngine.InputLegacyModule.dll" \
  -r:"$V/Managed/UnityEngine.UIModule.dll" -r:"$V/Managed/UnityEngine.TextRenderingModule.dll" \
  -r:"$GAME_MANAGED/UnityEngine.UI.dll" -r:"$GAME_MANAGED/Unity.TextMeshPro.dll" "$N/AokanaMac.cs"

ls -la "$O"
otool -L "$O/libaokana.dylib" "$O/AokanaEXTRA2" | grep -v ':$'
