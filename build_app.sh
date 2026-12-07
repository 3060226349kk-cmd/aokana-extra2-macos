#!/bin/zsh
# Assemble 苍之彼方的四重奏 EXTRA2.app (engine only; game data is mounted in place at launch).
# env: GAME (game folder), OUT (output .app),
#      METAL_SHADERS (MetalShaders.app from build_shaders.sh; default: the newest one under build/metal_player)
set -euo pipefail
P="${0:A:h}"; V="$P/vendor/unity-2021.3.15f1"; B="$P/build"; NB="$B/native"
GAME="${GAME:-$HOME/Projects/Gal/Aokana-EXTRA2/game}"; GD="$GAME/AokanaEXTRA2_Data"
NAME="苍之彼方的四重奏 EXTRA2"
OUT="${OUT:-$B/out/$(date +%Y%m%d-%H%M%S)/$NAME.app}"
[[ -f "$GD/data.unity3d" ]] || { echo "game data not found: $GD (set GAME=/path/to/the game folder)"; exit 1; }
[[ -f "$V/UnityPlayer.app/Contents/Frameworks/UnityPlayer.dylib" ]] || { echo "Unity runtime missing: run tools/stage_unity_runtime.sh"; exit 1; }
if [[ -z "${METAL_SHADERS:-}" ]]; then
  ms=("$B"/metal_player/*/MetalShaders.app(N/On))
  (( ${#ms} )) || { echo "no Metal shader build under $B/metal_player: run build_shaders.sh first"; exit 1; }
  METAL_SHADERS="${ms[1]}"
fi
echo "Metal shaders: $METAL_SHADERS"
# Always rebuild native & managed port components so edited sources never reuse stale binaries.
GAME="$GAME" "$P/native/build_native.sh"
[[ -f "$B/icon/AppIcon.icns" ]] || python3 -I "$P/tools/extract_exe_icon.py" "$GAME/AokanaEXTRA2.exe" "$B/icon/AppIcon.icns"

# Stage inside a temporary directory on the same volume as $OUT for atomic verification and mv.
mkdir -p "${OUT:h}"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/$NAME.app"
C="$APP/Contents"; RD="$C/Resources/Data"
mkdir -p "$C/MacOS" "$C/Frameworks" "$RD/Managed" "$C/Resources/zh-Hans.lproj"

# engine
cp "$NB/AokanaEXTRA2" "$C/MacOS/"
cp "$V/UnityPlayer.app/Contents/Frameworks/"*.dylib "$NB/libaokana.dylib" "$NB/libsteam_api.dylib" "$C/Frameworks/"
cp "$V/UnityPlayer.app/Contents/Resources/unity default resources" "$C/Resources/"
cp -R "$V/MacPlayerEntryPoint/Resources/MainMenu.nib" "$C/Resources/"
cp "$B/icon/AppIcon.icns" "$C/Resources/"
cp -R "$V/MonoBleedingEdge" "$C/MonoBleedingEdge"
uv run --no-project --quiet python -I - "$C/MonoBleedingEdge/etc/mono/config" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p, encoding="utf-8").read()
lib = "@executable_path/../Frameworks/libaokana.dylib"
s = re.sub(r'(<dllmap dll="(?:gdiplus|gdiplus\.dll|gdi32|gdi32\.dll)" target=")[^"]*(")', r"\g<1>" + lib + r"\g<2>", s)
s = s.replace('<dllentry dll="__Internal" name="CopyMemory"',
              f'<dllentry dll="{lib}" name="GetUserDefaultUILanguage" target="GetUserDefaultUILanguage"/>\n\t\t<dllentry dll="__Internal" name="CopyMemory"', 1)
s = s.replace("</configuration>",
    f'\t<dllmap dll="aokanaproc" target="{lib}"/>\n\t<dllmap dll="i:user32.dll" target="{lib}"/>\n'
    f'\t<dllmap dll="i:comdlg32.dll" target="{lib}"/>\n'
    '\t<dllmap dll="steam_api" target="@executable_path/../Frameworks/libsteam_api.dylib"/>\n'
    '\t<dllmap dll="sdkencryptedappticket" target="@executable_path/../Frameworks/libsteam_api.dylib"/>\n</configuration>')
open(p, "w", encoding="utf-8").write(s)
PY

# player data: patched data.unity3d + Metal-patched font bundle + the game's small runtime files
uv run --no-project --quiet --with UnityPy python -I "$P/tools/patch_data.py" "$GD/data.unity3d" "$RD/data.unity3d" "$METAL_SHADERS"
uv run --no-project --quiet --with UnityPy python -I "$P/tools/patch_font.py" "$GD/font" "$RD/font" "$METAL_SHADERS"
cp "$GD/sharedassets0.resource" "$GD/boot.config" "$GD/app.info" "$RD/"
for f in "$GD"/Managed/*.dll; do
  b="${f:t}"
  if [[ -f "$V/Managed/$b" ]]; then cp "$V/Managed/$b" "$RD/Managed/"            # Mac engine modules
  elif [[ -f "$V/unityjit-macos/$b" ]]; then cp "$V/unityjit-macos/$b" "$RD/Managed/"  # macOS class library
  else cp "$f" "$RD/Managed/"; fi                                                   # the game's own assemblies
done
cp "$NB/AokanaMac.dll" "$RD/Managed/"
uv run --no-project --quiet python -I - "$GD/ScriptingAssemblies.json" "$RD/ScriptingAssemblies.json" "$RD/RuntimeInitializeOnLoads.json" <<'PY'
import json, sys
sa = json.load(open(sys.argv[1], encoding="utf-8"))
sa["names"].append("AokanaMac.dll"); sa["types"].append(16)
json.dump(sa, open(sys.argv[2], "w", encoding="utf-8"), separators=(",", ":"))
entry = lambda m, t: {"assemblyName": "AokanaMac", "nameSpace": "", "className": "AokanaMacBootstrap",
                      "methodName": m, "loadTypes": t, "isUnityClass": False}
json.dump({"root": [entry("Init", 4), entry("BeforeSceneLoad", 1), entry("Start", 0)]},
          open(sys.argv[3], "w", encoding="utf-8"), separators=(",", ":"))
PY

cat > "$C/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
	<key>CFBundleLocalizations</key><array><string>zh_CN</string></array>
	<key>CFBundleDisplayName</key><string>$NAME</string>
	<key>CFBundleExecutable</key><string>AokanaEXTRA2</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>CFBundleIdentifier</key><string>io.github.aokana.extra2.macos</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundleName</key><string>$NAME</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>1.0</string>
	<key>CFBundleVersion</key><string>1</string>
	<key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
	<key>LSApplicationCategoryType</key><string>public.app-category.adventure-games</string>
	<key>LSMinimumSystemVersion</key><string>13.0</string>
	<key>NSHighResolutionCapable</key><true/>
	<key>NSMainNibFile</key><string>MainMenu</string>
	<key>NSPrincipalClass</key><string>PlayerApplication</string>
	<key>NSHumanReadableCopyright</key><string>原作 © sprite / NekoNyan · HIKARI FIELD。本机原生移植，游戏数据原位只读挂载。</string>
</dict>
</plist>
PLIST
printf 'CFBundleName = "%s";\nCFBundleDisplayName = "%s";\n' "$NAME" "$NAME" > "$C/Resources/zh-Hans.lproj/InfoPlist.strings"

# sign inside staging dir: strip xattrs, sign dylibs first, sign bundle, verify strictly BEFORE installing
xattr -cr "$APP"
codesign --force --sign - "$C/Frameworks/"*.dylib
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

# Roll back any existing target into ~/.Trash as .app.old (so emptying Trash won't trigger
# Launch Services unregister and evict the app from macOS Apps -> Games), then atomically rename verified bundle into place
if [[ -e "$OUT" ]]; then
  mkdir -p "$HOME/.Trash"
  TS="$(date +%Y%m%d-%H%M%S)"
  TRASH_DST="$HOME/.Trash/${OUT:t:r}-${TS}.${OUT:e}.old"
  while [[ -e "$TRASH_DST" ]]; do
    TS="${TS}_1"
    TRASH_DST="$HOME/.Trash/${OUT:t:r}-${TS}.${OUT:e}.old"
  done
  mv "$OUT" "$TRASH_DST"
  echo "moved previous bundle to Trash (rename back to .app to roll back): $TRASH_DST"
fi
mv "$APP" "$OUT"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$OUT" >/dev/null 2>&1 || true
du -sh "$OUT" | cat
shasum -a 256 "$OUT/Contents/MacOS/AokanaEXTRA2"
