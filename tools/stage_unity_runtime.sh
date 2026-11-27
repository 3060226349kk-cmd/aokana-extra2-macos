#!/bin/zsh
# Copy the Unity 2021.3.15f1 macOS runtime pieces the port needs out of an installed editor into
# vendor/unity-2021.3.15f1, and check every file against tools/unity_runtime.sha256.
#   UnityPlayer.app      arm64 Mono player (UnityPlayer.dylib, Mono runtime, "unity default resources")
#   Managed              the Mac engine modules (the game ships stripped Windows copies)
#   MacPlayerEntryPoint  MainMenu.nib
#   MonoBleedingEdge     etc/mono (config, machine.config)
#   unityjit-macos       the macOS class library (the game's own unityjit-win32 calls kernel32)
# The editor (Apple Silicon build, changeset e8e88683f834) comes from tools/install_editor.sh or Unity Hub;
# both put it at /Applications/Unity/Hub/Editor/2021.3.15f1/Unity.app.
# usage: tools/stage_unity_runtime.sh [path/to/Unity.app]
set -euo pipefail
P="${0:A:h:h}"; V="$P/vendor/unity-2021.3.15f1"; LIST="$P/tools/unity_runtime.sha256"
APP="${1:-${UNITY_APP:-/Applications/Unity/Hub/Editor/2021.3.15f1/Unity.app}}"
C="$APP/Contents"; M="$C/PlaybackEngines/MacStandaloneSupport"
[[ -d "$M/Variations/macos_arm64_player_nondevelopment_mono/UnityPlayer.app" ]] \
  || { echo "Unity 2021.3.15f1 (Apple Silicon) not found at $APP -- run tools/install_editor.sh first"; exit 1; }
typeset -A SRC
SRC=(
  UnityPlayer.app     "$M/Variations/macos_arm64_player_nondevelopment_mono/UnityPlayer.app"
  Managed             "$M/Variations/mono/Managed"
  MacPlayerEntryPoint "$M/Source/Player/MacPlayer/MacPlayerEntryPoint"
  MonoBleedingEdge    "$M/MonoBleedingEdge"
  unityjit-macos      "$C/MonoBleedingEdge/lib/mono/unityjit-macos"
)
missing=0; n=0
while IFS= read -r line; do
  rel="${line#*  }"; top="${rel%%/*}"; src="${SRC[$top]:-}/${rel#*/}"
  if [[ -z "${SRC[$top]:-}" || ! -f "$src" ]]; then echo "missing in the editor: $src"; missing=$((missing + 1)); continue; fi
  mkdir -p "$V/${rel:h}"; cp -p "$src" "$V/$rel"; n=$((n + 1))
done < "$LIST"
(( missing == 0 )) || { echo "$missing file(s) missing: is this really 2021.3.15f1 (e8e88683f834)?"; exit 1; }
if ( cd "$V" && shasum -a 256 -c --quiet "$LIST" ); then
  echo "staged $n files into $V (all SHA-256 match)"
else
  echo "SHA-256 mismatch: these files differ from the build this port was made with (see above)"; exit 1
fi
