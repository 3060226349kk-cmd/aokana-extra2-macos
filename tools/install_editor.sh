#!/bin/zsh
# Stream-install Unity 2021.3.15f1 (arm64) into the Unity Hub editor folder without storing the 3 GB .pkg.
# Payload offsets come from tools/xartoc.py on the same URL.
set -euo pipefail
URL="https://download.unity3d.com/download_unity/e8e88683f834/MacEditorInstallerArm64/Unity.pkg"
START=3566785; LEN=2981307209
DEST="/Applications/Unity/Hub/Editor/2021.3.15f1"
[[ -e "$DEST/Unity.app" ]] && { echo "already installed: $DEST/Unity.app"; exit 0; }
mkdir -p "$DEST/.extract"
cd "$DEST/.extract"
curl -sS -f -r "$START-$((START+LEN-1))" "$URL" | gunzip -c | cpio -id --quiet './Unity/Unity.app' './Unity/Unity.app/*'
mv "$DEST/.extract/Unity/Unity.app" "$DEST/Unity.app"
rmdir "$DEST/.extract/Unity" "$DEST/.extract"
# same framework symlink repair the pkg's postinstall does
F="$DEST/Unity.app/Contents/Frameworks"
for i in WebKit WebCore JavaScriptCore; do
  [[ -d "$F/$i.framework/Versions/A" ]] || continue
  ln -sfn A "$F/$i.framework/Versions/Current"
  for j in Headers PrivateHeaders Resources $i; do
    [[ -e "$F/$i.framework/Versions/A/$j" ]] && ln -sfn "Versions/Current/$j" "$F/$i.framework/$j"
  done
done
echo "installed: $DEST/Unity.app"
du -sh "$DEST/Unity.app" | cat
find "$DEST/Unity.app" | wc -l
