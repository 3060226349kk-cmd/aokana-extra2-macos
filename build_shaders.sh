#!/bin/zsh
# Compile every shader the game uses for Metal: regenerate the game's own shaders from their Vulkan programs,
# then let Unity 2021.3.15f1 build a minimal Metal-only macOS player with all of them always-included.
# The player lands in build/metal_player/<timestamp>/MetalShaders.app; build_app.sh takes the newest one.
# needs: the editor with an activated license (tools/install_editor.sh, then sign in to Unity Hub once),
#        spirv-cross (brew install spirv-cross), uv
# env: GAME (game folder), UNITY (the editor binary)
set -euo pipefail
P="${0:A:h}"; B="$P/build"; SH="$B/shaders"; PROJ="$B/shaderproj"
U="${UNITY:-/Applications/Unity/Hub/Editor/2021.3.15f1/Unity.app/Contents/MacOS/Unity}"
GD="${GAME:-$HOME/Projects/Gal/Aokana-EXTRA2/game}/AokanaEXTRA2_Data"
[[ -f "$GD/data.unity3d" ]] || { echo "game data not found: $GD (set GAME=/path/to/the game folder)"; exit 1; }
[[ -x "$U" ]] || { echo "Unity 2021.3.15f1 not found: $U (run tools/install_editor.sh)"; exit 1; }
command -v spirv-cross >/dev/null || { echo "spirv-cross not found (brew install spirv-cross)"; exit 1; }
"$P/tools/build_smolv_decode.sh"
mkdir -p "$SH" "$B/logs"

# 1. every shader name the game ships (data.unity3d plus the TextMeshPro copies in the font bundle)
uv run --no-project --quiet --with UnityPy python -I "$P/tools/shader_inventory.py" "$GD/data.unity3d" "$GD/font" --json "$SH/inventory.json" >/dev/null
uv run --no-project --quiet python -I -c "import json,sys; n=sorted({r['name'] for r in json.load(open(sys.argv[1]))}); open(sys.argv[2],'w').write('\n'.join(n)+'\n')" \
  "$SH/inventory.json" "$SH/names.txt"

# 2. a minimal Unity project
#    Assets/Editor                 the batch build script
#    Assets/GameShaders            the game's 14 own shaders, rebuilt as ShaderLab source from their Vulkan programs
#    Assets/TextMesh Pro/Shaders   TextMeshPro 3.0.6's shaders, from the package copy bundled with the editor
#    Unity's built-in shaders need nothing here: the editor compiles them from its own sources.
mkdir -p "$PROJ/Assets/Editor" "$PROJ/Assets/GameShaders" "$PROJ/Packages"
cp "$P/tools/unity/MetalShaderBuild.cs" "$PROJ/Assets/Editor/"
uv run --no-project --quiet --with UnityPy python -I "$P/tools/gen_custom_shaders.py" "$GD/data.unity3d" "$PROJ/Assets/GameShaders" \
  '^(BlurHorizontal|Tex(Blend|Desat|Invert|Mask|Static|StaticAdd|StaticMultiply|Whiteout)|a4kCNN/S[1-5])$'
if [[ ! -d "$PROJ/Assets/TextMesh Pro/Shaders" ]]; then
  TMP_SHA=1ce172027b906a30be33cefe7b2ee46e1c8d35f729359b8b9785fc120d57b637
  TMP_TGZ="${U:h:h}/Resources/PackageManager/Editor/com.unity.textmeshpro-3.0.6.tgz"
  if ! echo "$TMP_SHA  $TMP_TGZ" | shasum -a 256 -c - >/dev/null 2>&1; then
    TMP_TGZ="$B/src/com.unity.textmeshpro-3.0.6.tgz"; mkdir -p "${TMP_TGZ:h}"
    [[ -f "$TMP_TGZ" ]] || curl -sSfL -o "$TMP_TGZ" https://download.packages.unity.com/com.unity.textmeshpro/-/com.unity.textmeshpro-3.0.6.tgz
    echo "$TMP_SHA  $TMP_TGZ" | shasum -a 256 -c - >/dev/null || { echo "CHECKSUM MISMATCH: $TMP_TGZ"; exit 1; }
  fi
  uv run --no-project --quiet python -I "$P/tools/unitypackage_extract.py" "$TMP_TGZ" \
    "package/Package Resources/TMP Essential Resources.unitypackage" "$PROJ" "Assets/TextMesh Pro/Shaders/"
fi
[[ -f "$PROJ/Packages/manifest.json" ]] || cat > "$PROJ/Packages/manifest.json" <<'JSON'
{
  "dependencies": {
    "com.unity.textmeshpro": "3.0.6",
    "com.unity.ugui": "1.0.0",
    "com.unity.modules.ai": "1.0.0",
    "com.unity.modules.androidjni": "1.0.0",
    "com.unity.modules.animation": "1.0.0",
    "com.unity.modules.assetbundle": "1.0.0",
    "com.unity.modules.audio": "1.0.0",
    "com.unity.modules.cloth": "1.0.0",
    "com.unity.modules.director": "1.0.0",
    "com.unity.modules.imageconversion": "1.0.0",
    "com.unity.modules.imgui": "1.0.0",
    "com.unity.modules.jsonserialize": "1.0.0",
    "com.unity.modules.particlesystem": "1.0.0",
    "com.unity.modules.physics": "1.0.0",
    "com.unity.modules.physics2d": "1.0.0",
    "com.unity.modules.screencapture": "1.0.0",
    "com.unity.modules.terrain": "1.0.0",
    "com.unity.modules.terrainphysics": "1.0.0",
    "com.unity.modules.tilemap": "1.0.0",
    "com.unity.modules.ui": "1.0.0",
    "com.unity.modules.uielements": "1.0.0",
    "com.unity.modules.umbra": "1.0.0",
    "com.unity.modules.unityanalytics": "1.0.0",
    "com.unity.modules.unitywebrequest": "1.0.0",
    "com.unity.modules.unitywebrequestassetbundle": "1.0.0",
    "com.unity.modules.unitywebrequestaudio": "1.0.0",
    "com.unity.modules.unitywebrequesttexture": "1.0.0",
    "com.unity.modules.unitywebrequestwww": "1.0.0",
    "com.unity.modules.vehicles": "1.0.0",
    "com.unity.modules.video": "1.0.0",
    "com.unity.modules.vr": "1.0.0",
    "com.unity.modules.wind": "1.0.0",
    "com.unity.modules.xr": "1.0.0"
  }
}
JSON

# 3. the Metal-only player; transplant_shaders.py later matches its shaders to the game's by name
OUT="$B/metal_player/$(date +%Y%m%d-%H%M%S)/MetalShaders.app"
mkdir -p "${OUT:h}"
unity_rc=0
"$U" -batchmode -nographics -quit -projectPath "$PROJ" -executeMethod MetalShaderBuild.Build \
  -shaderList "$SH/names.txt" -out "$OUT" -logFile "$B/logs/metal-build.log" || unity_rc=$?
grep -E '\[MetalShaderBuild\]|Shader error|error:' "$B/logs/metal-build.log" | head -40 || true
if (( unity_rc != 0 )); then
  echo "Unity shader build failed (exit $unity_rc): see $B/logs/metal-build.log"
  exit "$unity_rc"
fi
[[ -d "$OUT" ]] || { echo "no player built: see $B/logs/metal-build.log"; exit 1; }
echo "PLAYER: $OUT"
