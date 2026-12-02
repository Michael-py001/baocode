# BaoCode Pro：本地构建与上游共存

BaoCode Pro 是自家 fork 的独立版本，带「常驻守护」开关、独立主题色和独立数据目录，可与上游官方 BaoCode 装在同一台机器上、按需切换。**上游安装不需要任何改动。**

## 隔离了什么

- 编译期 `BAOCODE_PRO` 定义：Dart 侧 `BuildFlavor`、`--dart-define`；原生侧经 CMake 的 `BAOCODE_PRO` 宏；守护 exe 单独编译时也传 `-DBAOCODE_PRO=true`。
- 数据目录：`%APPDATA%\BaoCodePro`（非 Pro 仍 `baocode`）；数据目录指针 `~/.baocode-pro/config-dir.json`；`BAOCODE_DATA_DIR` 仍可覆盖。
- 注册表：`HKCU\Software\BaoCodePro`（窗口状态、守护开关等）；单实例互斥体 `Local\BaoCodePro.SingleInstance`；窗口标题 `BaoCode Pro`。
- 安装包：独立 AppId、安装目录 `%LOCALAPPDATA%\Programs\BaoCodePro`、开始菜单/卸载项名 `BaoCode Pro`；不注册 `baocode://`、右键菜单、浏览器 native messaging、PATH/`code` 命令——这些仍归上游版。
- 更新：Pro 默认 `update.mode: none`，不会把自己更新成官方版（用户可在设置里改）。
- 主题色：Bao Dark/Light 的沙金色换成 Pro 的蓝紫色，只在打包时替换 bundle 内资源，不改仓库源文件，也不影响用户自选的其他主题。

## 路径一：绿色版文件夹（快速验证）

在仓库根目录的 PowerShell / Git Bash 里：

```bash
# 1. 完整编译 Pro 版（ARM 机器把 arch 改 arm64）。这步会同时产出安装包，
#    并编译守护 exe、把主题改成 Pro 色（都在 build\windows\x64\runner\Release）
dart run tool/build_windows.dart --pro --remote-release

# 2. 用启动脚本运行 bundle（脚本会准确指向 baocode.exe）
tool\bao_pro_run.cmd
```

守护 exe 的编译和主题换色发生在打包阶段，所以绿色版要跟正式包**同一次完整构建**才有 Pro 内容；`--build-only` 会在这些步骤之前返回，不适合单用作绿色版。启动脚本设了 `BAOCODE_PRO=1` 和数据目录兜底；直接双击 `build\windows\x64\runner\Release\baocode.exe` 也可以——编译期默认已是 Pro。

## 路径二：正式安装包

本机若没装 Inno Setup：

```bash
winget install --id JRSoftware.InnoSetup
```

然后打正式包：

```bash
dart run tool/build_windows.dart --pro --remote-release
```

产物：`build\installers\BaoCodePro-<版本>-setup.exe`（ARM 机器带 `-arm64`）。`--remote-release` 取已发布的服务端，避免本地编的服务端版本号未发布导致远程连接 404。

安装后核对：

- 安装目录是 `%LOCALAPPDATA%\Programs\BaoCodePro`，开始菜单/卸载项叫 `BaoCode Pro`；上游 BaoCode 仍在、未被改动。
- 设置 → 通用有「常驻守护」开关，默认开；主题是蓝紫色而非沙金色。
- 数据目录 `%APPDATA%\BaoCodePro`，与上游的设置、密钥、会话互不干扰。
- 设置 → 更新默认是「从不」。

## 真机验收守护开关

1. 启动 Pro → 设置 → 通用看到「常驻守护」默认开。
2. 关掉 → 完全退出 → 重开：任务管理器里不再有 `baocode-guard.exe`，内置 core 与终端/git 等子进程照常工作。
3. 再打开 → 完全退出 → 重开：`baocode-guard.exe` 回来，会话能恢复。

## 切换 flavor 的注意点

原生 `BAOCODE_PRO` 宏经 CMake 缓存；构建脚本在每次完整构建前删除 `build\windows\<arch>\CMakeCache.txt` 以避免 Pro 与普通版互相串味。`--pro` 与 `--channel` 不能同时使用。

## 边界（按需切换，不同时运行）

这个方案让两个版本**分别启动**互不干扰。若将来要**同时运行**，还有几处共享需要进一步隔离：远程屏幕的 `\\.\pipe\BaoCodeVddControl` / `BaoCodeVdd` 服务、浏览器 bridge 的文件锁、报告和诊断的少量固定路径。当前按需切换的用法不受影响。
