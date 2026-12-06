# Aokana EXTRA2 · Native macOS Port

[简体中文](README.md) | [日本語](README.ja.md) | **English**

This turns the Steam release of *Aokana: Four Rhythms Across the Blue – EXTRA2* (Unity 2021.3.15f1, Windows x86) into a macOS app that runs natively on Apple Silicon: arm64 code and Metal rendering, with no Wine, CrossOver or Rosetta.

This repository contains **no game files**. It also contains no Unity binaries and no compiled shaders. Please buy the game yourself. When you build, you point the build scripts (or your AI agent) at your own game folder. The game folder is only read: it is never modified and never copied into the app.

> This is an unofficial port. It is not affiliated with sprite, NekoNyan, HIKARI FIELD or Unity Technologies.

## How it works

- **Player swap**: the Windows Unity player is replaced with the macOS arm64 Mono player of the same version (2021.3.15f1). The game logic, `Assembly-CSharp.dll`, runs unchanged. The class library is swapped for the macOS one, because the game's own Windows copy calls into kernel32.
- **Shaders**: the game ships D3D11 and Vulkan shaders only. Unity's built-in shaders and the TextMeshPro shaders are compiled to Metal by the Unity editor from their official sources. The game's own 14 shaders are first turned back into ShaderLab source from their Vulkan programs, then compiled.
- **Native libraries**: `aokanaproc.dll` (WebP and Opus decoding, among others) is rewritten for arm64 on top of libwebp and libopus. The user32, comdlg32, kernel32 and GDI+ calls the game makes are implemented in `libaokana.dylib`. The Steam API is replaced with a stub, so Steam is not needed.
- **Data mount**: the launcher symlinks the files in your game folder into `~/Library/Application Support/AokanaEXTRA2/Mount`. Saves and logs live in the same folder.

## Test environment

| Item | Version |
|---|---|
| Machine | Apple M1 Pro (MacBook Pro 16-inch) |
| OS | macOS 27.2.1 (26B131) |
| Xcode | 27.2 (27B52), Apple clang 21.0.0, Swift 6.4.2 |
| Other | uv 0.12.17, mono 6.14.1 (only its `mcs` compiler is used), spirv-cross 1.4.363 |

**Requirements**: an Apple Silicon Mac and Xcode 26 or later. We have only built and tested in the environment above; older macOS or Xcode versions may not build or run. The app declares macOS 13 as its minimum, but nothing below 27.2 has been tested.

## Tested game version

The Steam release (published by NekoNyan / HIKARI FIELD), Simplified Chinese, Unity 2021.3.15f1. No other versions have been tested.

| File | SHA-256 |
|---|---|
| `AokanaEXTRA2_Data/data.unity3d` | `930db87ecb4386bc750d7f4399d517404ec346cd06b3accfef21465cf9d47902` |
| `AokanaEXTRA2_Data/Managed/Assembly-CSharp.dll` | `bc4519f8067d0af63d992d52eabfac9563b9cf69ca195edf37fd155bac8ed056` |

A different hash does not mean the port will fail; it only means that version is untested.

## Dependencies

- Xcode, including the command line tools
- Homebrew: `brew install uv mono spirv-cross`. Mono only provides the `mcs` compiler at build time; the finished app does not depend on it.
- The Unity 2021.3.15f1 editor (Apple Silicon build, changeset `e8e88683f834`): about 3 GB to download and 6.8 GB once installed.
- A free Unity Personal license. The editor only runs in batch mode after you sign in to Unity Hub with a Unity ID and activate the license once. Unity's terms apply.
- Network access: the build also downloads the libogg / libopus / opusfile / libwebp sources, the SMOL-V sources and two Python packages (UnityPy, dnfile). Source archives are checked against SHA-256 hashes.

## Building

```sh
export GAME="/path/to/Aokana EXTRA2"   # the game's root folder, the one containing AokanaEXTRA2_Data
tools/install_editor.sh                # 1. stream-install Unity 2021.3.15f1 into /Applications/Unity/Hub/Editor/2021.3.15f1
                                       # 2. install Unity Hub, sign in with a Unity ID, activate a Personal license
tools/stage_unity_runtime.sh           # 3. copy the macOS player runtime from the editor into vendor/, checking every SHA-256
./build_shaders.sh                     # 4. compile the Metal shaders -> build/metal_player/<time>/MetalShaders.app
./build_app.sh                         # 5. assemble the app -> build/out/<time>/苍之彼方的四重奏 EXTRA2.app
```

- For step 1 you can also install the same version through Unity Hub; it ends up in the same place.
- Step 5 rebuilds the native and managed port components (`native/build_deps.sh` for static libopus 1.3.1/libwebp, `native/build_native.sh` for the launcher, `libaokana.dylib`, Steam stub, and `AokanaMac.dll`), patches the font bundle with Metal shaders via `tools/patch_font.py`, strictly verifies codesigning in a temp staging folder, and atomically installs (moving any existing bundle to `~/.Trash`).
- Move the resulting `.app` to Applications or `~/Applications`. Once the shaders are compiled you can uninstall the editor and Unity Hub: step 5 only uses what is in `vendor/` and `build/`.
- To compile the shaders again, delete `build/shaderproj` and run step 4.

> **About step 4**: shader compilation succeeded in November 2026 with a Unity project set up by hand. The current `build_shaders.sh` automates that setup. Its editor-free parts (rebuilding the game's 14 shaders, extracting the TextMeshPro shaders) were tested locally, but the final step that runs the editor has not yet been run from scratch on a clean machine. If it fails, check `build/logs/metal-build.log`.

## Running

- On first launch, if the game is not in the default location (`~/Projects/Gal/Aokana-EXTRA2/game`), a dialog asks you to pick the game folder. The choice is remembered, and archive readability (`R_OK`) is checked before mounting.
- Saves, settings, automatic backups, and logs: `~/Library/Application Support/AokanaEXTRA2/` (`SaveData/`, `Backups/`, `Logs/Player.log`). All save writes go through POSIX atomic writes (tmp → `fsync` → rename), corrupted/truncated `.dat` files are quarantined into `Backups/`, and auto-backups rotate up to 20 archives.
- Menus (Simplified Chinese):
  - **编辑 (Edit)**: Cut/Copy/Paste/Select All bridged to both AppKit panels and Unity `TMP_InputField` (`⌘V` paste).
  - **显示 (Display)**: single full-screen toggle (`⌃⌘F`, notch-safe with XDR notification deduplication) and `限 60 帧（省电）` (default on; hardware 2:1 60 fps pacing on 120 Hz ProMotion without halving 60 Hz panels).
  - **Save management**: open save folder, manual ZIP backup, and Windows `SaveData` import (with pre-import ZIP backup, optional global-only `system.dat` whitelist mode to preserve progress slots, Full-CG `GFLG` flag normalization, and live hot-reload so quit never overwrites freshly imported saves).
- Trackpad stepping in ADV/Backlog switches automatically to smooth continuous scrolling in CG Gallery tall-image view; CoreAudio stream recovery resumes non-looping voices/SFX at the exact remaining sample offset; `SIGTERM` flushes saves atomically and exits cleanly.
- The internal resolution goes up to 2560×1440, as in the original.

## Verification status & not yet confirmed live

Static auditing (845/845 P/Invoke table closure, 76/76 active Metal shaders) and offscreen Metal A–D end-to-end QA (title, settings, story advance, backlog, streaming voice recovery, CG/music gallery, Sprite Viewer, save/load roundtrip with thumbnails, live Windows save import, graceful `SIGTERM` exit) have all passed. The following still await live foreground playtesting:

- Physical 120 Hz visual pacing, lid sleep/wake, and display/audio device hotplug
- Live foreground OP / ED video viewing
- 图像高清化 (a4kCNN upscaling) at 2K in live play
- Automatic cursor movement

If something breaks, please open an issue and attach `Player.log`.

## Notes for AI agents

If you are an agent building this for a player:

1. Ask the player for the path of their game folder first. Never copy game files into the repository or commit them.
2. Check the version against the SHA-256 table above. If it does not match, tell the player that this version is untested before you continue.
3. The Unity Hub sign-in in step 2 must be done by the player in person. Do not type account names or passwords for them.
4. Run the steps under "Building" in order. The comment at the top of each script explains what it does and which environment variables it reads. When something fails, read the script output and `build/logs/` first.

## Layout

| Path | Contents |
|---|---|
| `build_app.sh` | assembles the `.app`: copies the player, writes Info.plist, patches `data.unity3d`, signs |
| `build_shaders.sh` | sets up the shader project and compiles the Metal shaders with Unity |
| `native/launcher.m` | app entry point: finds the game folder, mounts the data, starts the Unity player |
| `native/aokana_native.m` | `libaokana.dylib`: aokanaproc (WebP / Opus / InitAspect), a Win32 and GDI+ subset, the dataPath redirect, the 60 fps cap, the full-screen canvas fix |
| `native/AokanaMac.cs` | managed bootstrap: registers internal calls, fixes TextMeshPro materials |
| `native/gen_steam_stub.py` | generates the steam_api stub from the game's Steamworks.NET declarations |
| `native/build_deps.sh`, `native/build_native.sh` | static dependencies, native parts |
| `tools/stage_unity_runtime.sh`, `tools/unity_runtime.sha256` | runtime extraction from the editor and its checksums |
| `tools/install_editor.sh` | stream-installs the editor without Unity Hub |
| `tools/patch_data.py`, `tools/patch_font.py`, `tools/transplant_shaders.py` | produce the macOS `data.unity3d` and font bundle: graphics API set to Metal, Metal shaders swapped in by name |
| `tools/gen_custom_shaders.py`, `tools/build_smolv_decode.sh`, `tools/unitypackage_extract.py`, `tools/unity/MetalShaderBuild.cs` | shader reconstruction and compilation |
| `tools/extract_exe_icon.py` | extracts the icon from the game's exe |
| `tools/qa_run.zsh`, `tools/qa_refresh.zsh` and others | test and analysis scripts (test runs with isolated saves, screenshots, GPU/CPU sampling, Unity file inspection) |

## Credits

- [leycec/aokana-linux](https://github.com/leycec/aokana-linux), the Linux port of the main *Aokana* game, where the idea of swapping the Unity player comes from
- [UnityPy](https://github.com/K0lb3/UnityPy), [SPIRV-Cross](https://github.com/KhronosGroup/SPIRV-Cross), [SMOL-V](https://github.com/aras-p/smol-v), [dnfile](https://github.com/malwarefrank/dnfile)
- libopus, libogg and opusfile (Xiph.Org), libwebp (Google)
- The Unity player, editor and TextMeshPro are copyright Unity Technologies. Players download them from Unity themselves; this repository does not distribute them.

## License

The code in this repository is released under the [GPL-2.0-or-later](LICENSE) (version 2 of the GPL or, at your option, any later version). The license does not cover the game itself, the Unity runtime or other third-party components.
