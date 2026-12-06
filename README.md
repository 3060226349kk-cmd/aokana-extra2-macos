# 苍之彼方的四重奏 EXTRA2 · Mac 原生移植

**简体中文** | [日本語](README.ja.md) | [English](README.en.md)

把 Steam 版《苍之彼方的四重奏 EXTRA2》（Unity 2021.3.15f1，Windows x86）做成在 Apple Silicon 上原生运行的 macOS 应用：arm64 指令、Metal 渲染，不经过 Wine、CrossOver 或 Rosetta。

本仓库**不含任何游戏文件**，也不含 Unity 的二进制文件和编译好的着色器。游戏请自行购买正版。构建时把您自己的游戏目录交给构建脚本（或交给您的 AI agent）。游戏目录只会被读取，不会被修改，也不会被复制进应用。

> 这是非官方移植，与 sprite、NekoNyan、HIKARI FIELD、Unity Technologies 均无关。

## 原理

- **播放器替换**：用同版本（2021.3.15f1）的 Unity macOS arm64 Mono 播放器换掉 Windows 播放器，游戏逻辑 `Assembly-CSharp.dll` 原样运行。类库换成 macOS 版（游戏自带的 Windows 版类库会调用 kernel32）。
- **着色器**：游戏只带 D3D11 和 Vulkan 版本。Unity 内置着色器和 TextMeshPro 着色器由 Unity 编辑器从官方源码编译成 Metal；游戏自带的 14 个着色器先从 Vulkan 程序还原成 ShaderLab 源码，再编译成 Metal。
- **原生库**：`aokanaproc.dll`（WebP、Opus 解码等）用 libwebp 和 libopus 重写为 arm64 版本；游戏用到的 user32、comdlg32、kernel32 和 GDI+ 调用由 `libaokana.dylib` 实现；Steam 接口换成桩库，不需要 Steam。
- **数据挂载**：启动器把游戏目录里的文件以符号链接挂到 `~/Library/Application Support/AokanaEXTRA2/Mount`，存档和日志也放在这个目录下。

## 测试环境

| 项目 | 版本 |
|---|---|
| 机型 | Apple M1 Pro（MacBook Pro 16 英寸） |
| 系统 | macOS 27.2.1（26B131） |
| Xcode | 27.2（27B52），Apple clang 21.0.0，Swift 6.4.2 |
| 其他 | uv 0.12.17、mono 6.14.1（只用其中的 `mcs` 编译器）、spirv-cross 1.4.363 |

**系统要求**：Apple Silicon Mac，Xcode 26 或更新版本。我们只在上表环境中构建和测试过；更早的 macOS 或 Xcode 版本不保证能编译或运行。生成的应用标注的最低系统是 macOS 13，但在 27.2 以下没有测试过。

## 已测试的游戏版本

Steam 版（NekoNyan / HIKARI FIELD 发行），简体中文，Unity 2021.3.15f1。其他版本没有测试过。

| 文件 | SHA-256 |
|---|---|
| `AokanaEXTRA2_Data/data.unity3d` | `930db87ecb4386bc750d7f4399d517404ec346cd06b3accfef21465cf9d47902` |
| `AokanaEXTRA2_Data/Managed/Assembly-CSharp.dll` | `bc4519f8067d0af63d992d52eabfac9563b9cf69ca195edf37fd155bac8ed056` |

哈希对不上不代表一定不能用，只说明那个版本没有测试过。

## 依赖

- Xcode（含命令行工具）
- Homebrew：`brew install uv mono spirv-cross`。mono 只在构建时提供 `mcs` 编译器，生成的应用不依赖它。
- Unity 2021.3.15f1 编辑器（Apple Silicon 版，changeset `e8e88683f834`）。下载约 3 GB，安装后约占 6.8 GB。
- 免费的 Unity Personal 许可证：需要用 Unity ID 在 Unity Hub 里登录并激活一次，编辑器的批处理模式才能运行。使用 Unity 须遵守 Unity 的条款。
- 网络：构建时还会下载 libogg / libopus / opusfile / libwebp 源码、SMOL-V 源码和 Python 包（UnityPy、dnfile）。源码包都有 SHA-256 校验。

## 构建

```sh
export GAME="/path/to/Aokana EXTRA2"   # 游戏根目录，里面有 AokanaEXTRA2_Data
tools/install_editor.sh                # 1. 流式安装 Unity 2021.3.15f1 到 /Applications/Unity/Hub/Editor/2021.3.15f1
                                       # 2. 安装 Unity Hub，登录 Unity ID，激活 Personal 许可证
tools/stage_unity_runtime.sh           # 3. 从编辑器复制 macOS 播放器运行时到 vendor/，逐个文件校验 SHA-256
./build_shaders.sh                     # 4. 编译 Metal 着色器 → build/metal_player/<时间>/MetalShaders.app
./build_app.sh                         # 5. 组装应用 → build/out/<时间>/苍之彼方的四重奏 EXTRA2.app
```

- 第 1 步也可以改用 Unity Hub 安装同一版本，安装位置相同。
- 第 5 步会自动重编译原生与托管组件（`native/build_deps.sh` 静态编译 libopus 1.3.1 等依赖，`native/build_native.sh` 编译启动器、`libaokana.dylib`、Steam 桩库与引导程序集），使用 `tools/patch_font.py` 为字体包注入 Metal 着色器，在临时目录严格验签后原子安装（若目标路径已有旧包，先移入 `~/.Trash` 留作回滚副本）。
- 把生成的 `.app` 移到「应用程序」或 `~/Applications` 即可。着色器编译完成后，编辑器和 Unity Hub 可以卸载：第 5 步只用到 `vendor/` 和 `build/` 里的东西。
- 想重新编译着色器时，删掉 `build/shaderproj`，再运行第 4 步。

> **关于第 4 步**：着色器编译在 2026 年 11 月用手工搭建的 Unity 工程跑通过。现在的 `build_shaders.sh` 把搭工程这一步做成了自动化脚本，其中不依赖编辑器的部分（还原 14 个游戏着色器、提取 TextMeshPro 着色器）在本机测试过，但调用编辑器的最后一步还没有在全新环境里从头跑过。失败时请查看 `build/logs/metal-build.log`。

## 运行

- 首次启动时如果在默认位置（`~/Projects/Gal/Aokana-EXTRA2/game`）找不到游戏，会弹出对话框让您选择游戏文件夹，之后会记住这个位置；挂载前会自动检查全部资源包可读权限，遇权限问题给出修复命令。
- 存档、设置、自动备份与日志：`~/Library/Application Support/AokanaEXTRA2/`（`SaveData/`、`Backups/`、`Logs/Player.log`）。存档写入统一走 POSIX 原子落盘（临时文件 → `fsync` → 原子重命名），启动与导入前自动生成清单摘要备份（保留最近 20 份），损坏或截断的 `.dat` 存档会自动隔离进 `Backups/` 防止卡死。
- 菜单栏（简体中文）：
  - 「编辑」：标准剪切/拷贝/粘贴/全选，同时支持系统弹窗与游戏内 `TMP_InputField`（如存档备注、Sprite Viewer）的 `⌘V` 粘贴。
  - 「显示」：唯一全屏幕入口（`⌃⌘F`，自动扣除刘海安全区并去重 XDR 通知风暴）；「限 60 帧（省电）」在 120 Hz ProMotion 屏上默认开启（硬件二分频 60 FPS，60 Hz 屏保持 60 FPS 不降半）。
  - 存档管理：在访达中打开存档文件夹、立即备份全部存档、从 Windows `SaveData` 文件夹导入（支持「仅导入全局进度 `system.dat`」白名单模式避免覆盖进度槽，支持全 CG `GFLG` 标记补全，局内热导入自动刷新内存防退出回写）。
- 触控板支持：剧情/履历/音乐鉴赏按步长防误跳，CG 鉴赏长图模式自动切换连续平滑滚动；`SIGTERM` / 退出自动原子刷盘；音频中断后自动按剩余样本重建流并同步播放进度。
- 内部渲染分辨率最高 2560×1440，和原版一样。

## 验证状态与尚未实测项

目前已完成静态全表审计（845/845 P/Invoke 100% 闭合、76/76 活跃 Metal 着色器校验）及离屏 Metal A–D 全闭环验证（标题、设置、剧情推进、履历、语音流恢复、CG/音乐鉴赏、Sprite Viewer、存档读写与缩略图、Windows 存档热导入、`SIGTERM` 优雅退出）。以下项仍待前台实机长时间游玩进一步确认：

- 物理屏 120 Hz 肉眼帧率与真实合盖休眠 / 外设热插拔中断
- OP / ED 视频前台实际观感
- 2K 分辨率下的「图像高清化」（a4kCNN）实机画质与负载
- 光标自动移动

遇到问题请开 issue，并附上 `Player.log`。

## 给 AI agent 的说明

如果您是替玩家构建的 agent：

1. 先向玩家要游戏目录的路径。不要把任何游戏文件复制或提交进仓库。
2. 用上面的 SHA-256 表核对版本；对不上时先告诉玩家「这个版本没有测试过」，再继续。
3. 第 2 步必须由玩家本人在 Unity Hub 里登录，不要替玩家输入账号或密码。
4. 按「构建」一节的顺序执行。每个脚本开头的注释写明了用途和环境变量。出错时先读脚本输出和 `build/logs/`。

## 目录

| 路径 | 内容 |
|---|---|
| `build_app.sh` | 组装 `.app`：复制播放器、写 Info.plist、给 `data.unity3d` 打补丁、签名 |
| `build_shaders.sh` | 搭建着色器工程并用 Unity 编译 Metal 着色器 |
| `native/launcher.m` | 应用入口：找到游戏目录、挂载数据、启动 Unity 播放器 |
| `native/aokana_native.m` | `libaokana.dylib`：aokanaproc（WebP / Opus / InitAspect）、Win32 与 GDI+ 子集、dataPath 重定向、60 帧限制、全屏画布修正 |
| `native/AokanaMac.cs` | 托管侧引导：注册内部调用、修正 TextMeshPro 材质 |
| `native/gen_steam_stub.py` | 根据游戏里的 Steamworks.NET 声明生成 steam_api 桩库 |
| `native/build_deps.sh`、`native/build_native.sh` | 静态依赖库、原生部件 |
| `tools/stage_unity_runtime.sh`、`tools/unity_runtime.sha256` | 从编辑器提取运行时并校验 |
| `tools/install_editor.sh` | 不经 Unity Hub 流式安装编辑器 |
| `tools/patch_data.py`、`tools/patch_font.py`、`tools/transplant_shaders.py` | 生成 macOS 用的 `data.unity3d` 与字体包：图形 API 改为 Metal，按名称换入 Metal 着色器 |
| `tools/gen_custom_shaders.py`、`tools/build_smolv_decode.sh`、`tools/unitypackage_extract.py`、`tools/unity/MetalShaderBuild.cs` | 着色器还原与编译 |
| `tools/extract_exe_icon.py` | 从游戏 exe 提取图标 |
| `tools/qa_run.zsh`、`tools/qa_refresh.zsh` 等 | 测试与分析用的脚本（隔离存档的试运行、截图、GPU/CPU 采样、Unity 文件检查） |

## 致谢

- [leycec/aokana-linux](https://github.com/leycec/aokana-linux)：《苍之彼方的四重奏》本篇的 Linux 移植，替换 Unity 播放器的思路来自这里
- [UnityPy](https://github.com/K0lb3/UnityPy)、[SPIRV-Cross](https://github.com/KhronosGroup/SPIRV-Cross)、[SMOL-V](https://github.com/aras-p/smol-v)、[dnfile](https://github.com/malwarefrank/dnfile)
- libopus、libogg、opusfile（Xiph.Org）、libwebp（Google）
- Unity 播放器、编辑器和 TextMeshPro 的版权属于 Unity Technologies，由玩家自己从 Unity 官方下载，本仓库不分发

## 许可证

本仓库的代码以 [GPL-2.0-or-later](LICENSE)（GPL 第 2 版或任何更新版本）发布。许可证不涵盖游戏本身、Unity 运行时和其他第三方组件。
