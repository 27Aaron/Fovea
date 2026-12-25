<div align="center">

<h3>Fovea</h3>

<p><img src="https://raw.githubusercontent.com/27Aaron/27Aaron/main/assets/dividers/laser.svg" width="520" alt="" /></p>

<p>
  <a href="README.md">English</a> &nbsp;·&nbsp; <strong>简体中文</strong>
</p>

<p>
  <strong>纯 Swift + AppKit 打造的原生 macOS 菜单栏显示器管理工具，零第三方依赖。</strong>
</p>

<p>
  <a href="https://github.com/27Aaron/Fovea/releases/latest"><picture><source media="(prefers-color-scheme: dark)" srcset="https://img.shields.io/github/v/release/27Aaron/Fovea?style=for-the-badge&label=release&color=84CCCA&labelColor=1B1B1D" /><source media="(prefers-color-scheme: light)" srcset="https://img.shields.io/github/v/release/27Aaron/Fovea?style=for-the-badge&label=release&color=2E8088&labelColor=F7F2EE" /><img alt="Latest Release" src="https://img.shields.io/github/v/release/27Aaron/Fovea?style=for-the-badge&label=release&color=2E8088&labelColor=F7F2EE" /></picture></a>
  <a href="#下载与安装"><picture><source media="(prefers-color-scheme: dark)" srcset="https://img.shields.io/badge/macOS-14.0%2B-F29A94?style=for-the-badge&logo=apple&logoColor=F2F2F4&labelColor=1B1B1D" /><source media="(prefers-color-scheme: light)" srcset="https://img.shields.io/badge/macOS-14.0%2B-CE514F?style=for-the-badge&logo=apple&logoColor=2B2A2C&labelColor=F7F2EE" /><img alt="macOS 14.0+" src="https://img.shields.io/badge/macOS-14.0%2B-CE514F?style=for-the-badge&logo=apple&logoColor=2B2A2C&labelColor=F7F2EE" /></picture></a>
  <a href="#构建与打包"><picture><source media="(prefers-color-scheme: dark)" srcset="https://img.shields.io/badge/arch-arm64%20%7C%20x86__64-95D1A2?style=for-the-badge&logo=macos&logoColor=F2F2F4&labelColor=1B1B1D" /><source media="(prefers-color-scheme: light)" srcset="https://img.shields.io/badge/arch-arm64%20%7C%20x86__64-3D8051?style=for-the-badge&logo=macos&logoColor=2B2A2C&labelColor=F7F2EE" /><img alt="arch arm64 | x86_64" src="https://img.shields.io/badge/arch-arm64%20%7C%20x86__64-3D8051?style=for-the-badge&logo=macos&logoColor=2B2A2C&labelColor=F7F2EE" /></picture></a>
  <a href="https://www.swift.org"><picture><source media="(prefers-color-scheme: dark)" srcset="https://img.shields.io/badge/lang-Swift-F2C478?style=for-the-badge&logo=swift&logoColor=F2F2F4&labelColor=1B1B1D" /><source media="(prefers-color-scheme: light)" srcset="https://img.shields.io/badge/lang-Swift-B8781C?style=for-the-badge&logo=swift&logoColor=2B2A2C&labelColor=F7F2EE" /><img alt="Swift" src="https://img.shields.io/badge/lang-Swift-B8781C?style=for-the-badge&logo=swift&logoColor=2B2A2C&labelColor=F7F2EE" /></picture></a>
  <a href="LICENSE"><picture><source media="(prefers-color-scheme: dark)" srcset="https://img.shields.io/badge/license-GPL--3.0-84CCCA?style=for-the-badge&logo=opensourceinitiative&logoColor=F2F2F4&labelColor=1B1B1D" /><source media="(prefers-color-scheme: light)" srcset="https://img.shields.io/badge/license-GPL--3.0-2E8088?style=for-the-badge&logo=opensourceinitiative&logoColor=2B2A2C&labelColor=F7F2EE" /><img alt="GPL-3.0 License" src="https://img.shields.io/badge/license-GPL--3.0-2E8088?style=for-the-badge&logo=opensourceinitiative&logoColor=2B2A2C&labelColor=F7F2EE" /></picture></a>
</p>

[核心特性](#核心特性) &nbsp;·&nbsp; [下载与安装](#下载与安装) &nbsp;·&nbsp; [命令行与快捷指令](#命令行与快捷指令) &nbsp;·&nbsp; [操作指南](#操作指南) &nbsp;·&nbsp; [权限与兼容性](#权限与兼容性) &nbsp;·&nbsp; [构建与打包](#构建与打包)

</div>

## 核心特性

- **亮度、HDR 与尼特同步**：内置屏与 Apple 显示器使用原生 DisplayServices 调光，外接屏通过 DDC/CI（Apple Silicon `IOAVService` / Intel I2C）调节硬件亮度并支持 Gamma 回退。提供平滑亮度过渡、单屏 HDR 开关、EDR 额外亮度增强、自动亮度同步、跨屏尼特（nit）匹配、实时亮度读数与峰值校准、低于 0% 夜间调光及 3 秒长按软熄屏。
- **硬件音量与输入源切换**：外接屏 DDC/CI 硬件音量与一键静音（含 CoreAudio 路由）；支持 VCP `0x60` HDMI / DisplayPort / USB-C 输入源切换、自定义端口码与 KVM 切源断连处理。
- **分辨率、缩放与 HiDPI**：内置分级缩放滑块，列出系统可用及隐藏分辨率与刷新率（含 VRR）；支持屏幕旋转、设为主屏、内置屏隐藏刘海；提供原子化原生 HiDPI Override（支持软重连）与免重启虚拟 HiDPI 镜像（保持原有排布）。
- **色彩模式、ICC 与 GPU 抖色**：按当前时序切换外接屏位深、RGB / YCbCr、全/有限范围及 SDR / HDR10，唤醒与重连后自动保护恢复；支持 ICC 颜色描述文件、Apple 参考预设，以及 Apple Silicon 硬件 GPU 抖色开关。
- **实屏光学边缘对齐**：免辅助功能权限的接缝对齐浮层，提供厘米标尺、双亮激光引导线、拖拽与方向键微调、撤销/重做、EDID / 手动物理尺寸校准、跨屏指针平滑穿越，以及按多屏组合自动恢复已保存排列。
- **多屏预设与独立虚拟屏**：保存、应用与更新多屏显示预设；支持创建独立虚拟显示器；提供物理副屏软开关、防熄灭最后一块物理屏保护及外接底座自动关闭内置屏。
- **快捷工具栏、玻璃 HUD 与 11 国语言**：底部常驻深色模式、夜览、原彩、防休眠工具栏；菜单栏图标支持滚轮调亮度；重制交互式玻璃亮度 OSD、快捷键提示与硬件信息屏幕识别卡；内置 11 国语言（`de`、`en`、`es`、`fr`、`it`、`ja`、`ko`、`pt-BR`、`ru`、`zh-Hans`、`zh-Hant`）。
- **自动化、诊断日志与原地更新**：内置本地 Unix Socket IPC、`foveactl` 命令行工具与 AI Agent Skill 安装器、Apple 快捷指令（`AppIntents`）、脱敏滚动诊断日志及带 SHA-256 与签名校验的应用内更新器。

## 下载与安装

运行环境要求 **macOS 14.0 及以上**，提供 Apple Silicon（`arm64`）与 Intel（`x86_64`）通用二进制。

1. 前往 [GitHub Releases](https://github.com/27Aaron/Fovea/releases/latest) 下载最新版本的 `Fovea-<version>-macOS.dmg`（或 `.zip`）。
2. 将 `Fovea.app` 拖入 `/Applications` 文件夹并启动。
3. 后续更新可在「偏好设置 → 常规 → 检查更新」中下载校验并原地覆盖安装。

> [!NOTE]
> 发布包采用临时签名（未经 Apple 公证），首次打开如提示“无法验证开发者”或“已损坏”，在终端移除隔离属性后重新打开即可：
>
> ```bash
> xattr -cr /Applications/Fovea.app
> ```

## 命令行与快捷指令

Fovea 内置本地 CLI 工具 `foveactl`（通过私有 Unix Socket 与运行中的 Fovea 通信），并原生集成 **Apple 快捷指令**（`AppIntents`）。

```bash
# 将 foveactl 软链至 PATH（可选）
ln -sf /Applications/Fovea.app/Contents/MacOS/foveactl /usr/local/bin/foveactl

# 以 JSON 查看全部显示器、预设与系统工具状态
foveactl --json status

# 调节亮度、切换 DDC 信号源、应用预设或开启防休眠
foveactl brightness set 75 --display external
foveactl input set HDMI2 --display external
foveactl preset apply "Work"
foveactl keep-awake on 2h

# 为 Claude Code 或 Codex 安装内置 Fovea Skill
foveactl skill install claude
foveactl skill install codex
```

执行 `foveactl --help` 可查看全部子命令（`brightness`、`volume`、`input`、`hdr`、`boost`、`rotation`、`main`、`notch`、`power`、`preset`、`virtual`、`dark-mode`、`night-shift`、`true-tone`、`keep-awake`、`refresh`）。

## 操作指南

### 菜单栏与快捷键

| 操作 | 触发方式 | 说明 |
| --- | --- | --- |
| 打开面板 | 左键点击菜单栏图标 | 默认展开当前屏幕卡片；点击卡片标题栏展开或收起详情 |
| 滚轮调亮度 | 在菜单栏图标上滚动滚轮 | 无需打开面板，直接调节显示器亮度 |
| 快捷菜单 | 右键或 <kbd>Control</kbd> + 点击图标 | 识别所有屏幕、屏幕对齐校准、刷新显示器 <kbd>⌘R</kbd>、偏好设置 <kbd>⌘,</kbd>、退出 <kbd>⌘Q</kbd> |
| 静音切换 | 点击音量滑块左侧喇叭图标 | 记忆静音前音量，再次点击恢复 |
| 调节亮度 | <kbd>F1</kbd> / <kbd>F2</kbd>（外接键盘 <kbd>F14</kbd> / <kbd>F15</kbd>） | 调节目标屏幕亮度并显示交互式玻璃 OSD；按住 <kbd>⌥</kbd> 调节内置屏 |
| 外接屏软熄屏 | 亮度降至 `1%` 后松手，再长按亮度减 `3s` | 仅在关闭“低于 0% 夜间调光”时生效；轻按亮度键立即恢复 |
| 调节音量与静音 | <kbd>F10</kbd> / <kbd>F11</kbd> / <kbd>F12</kbd> | 输出路由至支持 DDC 的外接显示器时直接控制硬件音量 |
| 精细步进 | <kbd>⌥</kbd> + <kbd>⇧</kbd> + 亮度或音量键 | 以更小步长微调亮度或音量 |
| 全局快捷键 | 「偏好设置 → 快捷键」自定义组合键 | 免辅助功能权限，覆盖亮度、音量、静音、预设与 DDC 信号源切换 |

### 屏幕对齐校准

| 操作 | 触发方式 | 说明 |
| --- | --- | --- |
| 拖拽对齐 | 拖动接缝处的蓝边 | 沿接缝移动副屏，按住 <kbd>⌥</kbd> 临时禁用磁性吸附 |
| 方向键微调 | <kbd>↑</kbd> / <kbd>↓</kbd> 或 <kbd>←</kbd> / <kbd>→</kbd> | 默认每次 `2 pt`；按住 <kbd>⌥</kbd> 为 `1 pt`，按住 <kbd>⇧</kbd> 为 `16 pt` |
| 快捷操作 | <kbd>1</kbd> / <kbd>2</kbd> / <kbd>3</kbd>、<kbd>Tab</kbd>、<kbd>Space</kbd> | 快速顶/中/底（或左/中/右）对齐；多接缝时 <kbd>Tab</kbd> 切换接缝；按住 <kbd>Space</kbd> 临时隐藏辅助线 |
| 撤销与重做 | <kbd>⌘Z</kbd> / <kbd>⇧⌘Z</kbd> | 多步撤销与重做；控制条支持互换屏幕、还原/恢复已保存排列与对角线校准 |
| 保存或取消 | <kbd>Return</kbd> / <kbd>Esc</kbd> | <kbd>Return</kbd> 写入并按多屏组合记忆排列；<kbd>Esc</kbd> 放弃本次修改 |

> [!TIP]
> 在「偏好设置 → 显示器」中可按显示器配置调光方式与硬件音量模式、校准峰值亮度与物理对角线尺寸、管理 VCP `0x60` 信号源端口，并在底部一键「复制诊断」或「导出日志」。

## 权限与兼容性

- **辅助功能**：仅键盘亮度键与音量键接管需要；菜单栏控制、全局快捷键、`foveactl`、快捷指令与屏幕对齐校准均无需此权限。
- **管理员密码**：仅开启或移除原生 HiDPI Override 写入 `/Library/Displays/Contents/Resources/Overrides/` 时需要；其余功能均无需管理员权限。
- **系统兼容性**：已在 macOS 14+ 验证；部分硬件能力依赖 macOS 私有接口，如在系统升级后出现异常，可附带导出日志提交 [Issue](https://github.com/27Aaron/Fovea/issues)。

<details>
<summary>常见问题与排查</summary>

- **外接屏亮度或音量无响应**：先确认显示器 OSD 菜单已开启 DDC/CI。部分 USB-C 扩展坞、DisplayLink 底座或 M1/M2 HDMI 转接线会拦截 DDC/CI，可在「偏好设置 → 显示器」中将调光方式切换为软件调光。
- **本地重编后辅助功能权限失效**：执行一次 `./scripts/setup-signing.sh local-cert` 创建持久化本地自签名证书，后续本地构建即可保留授权。
- **校验安装包完整性**：对比每次 Release 附带的 `SHA256SUMS.txt`（`shasum -a 256 -c SHA256SUMS.txt`）。

</details>

## 构建与打包

从源码编译与运行测试需要完整版 Xcode（macOS 14.0+ SDK）。

```bash
./scripts/build-app.sh              # 构建当前架构 Release .app（输出至 dist/Fovea.app）
./scripts/build-app.sh --universal  # 构建 arm64 + x86_64 通用二进制 .app
./scripts/install-app.sh            # 构建并原子替换安装至 /Applications/Fovea.app
./scripts/build-dmg.sh --universal  # 构建并打包通用二进制 .dmg
./scripts/package-release.sh        # 打包通用二进制 .zip + .dmg + SHA256SUMS.txt
```

<details>
<summary>展开校验、测试、签名与开发命令</summary>

若 `xcode-select` 默认指向 Command Line Tools，先指定 `DEVELOPER_DIR`：

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./scripts/lint.sh                      # 静态、架构策略与本地化词条校验
./scripts/lint.sh --full               # 完整校验 + 单元测试 + 双架构编译
swift build                            # 编译 Debug 版本
swift test                             # 运行全部单元测试
swift build --arch x86_64              # 交叉编译 Intel 架构
./scripts/setup-signing.sh local-cert  # 创建本地自签名证书以保留辅助功能授权
```

</details>

## 目录结构

| 路径 | 说明 |
| --- | --- |
| [`Sources/CFoveaBridge/`](Sources/CFoveaBridge/) | CoreGraphics、SkyLight 与 ARM64 `IOAVService` C/ObjC 桥接声明 |
| [`Sources/FoveaCore/`](Sources/FoveaCore/) | 共享模型、DDC/CI、音频、HDR/EDR、HiDPI、虚拟屏、预设、对齐引擎、IPC 服务与更新器 |
| [`Sources/Fovea/`](Sources/Fovea/) | 菜单栏面板、胶囊滑块、玻璃 OSD 与识别浮层、对齐 HUD、AppIntents 与偏好设置窗口 |
| [`Sources/foveactl/`](Sources/foveactl/) | 命令行客户端与 AI Agent Skill 安装器 |
| [`Tests/FoveaCoreTests/`](Tests/FoveaCoreTests/) | 核心协议、HiDPI、对齐几何、日志更新与架构守卫单元测试 |
| [`Resources/`](Resources/) | `Info.plist`、应用图标 `AppIcon.icns` 与 11 国语言 `Localizable.xcstrings` |
| [`scripts/`](scripts/) | 静态校验（`lint.sh`）、本地化校验、AppIntents 元数据、图标生成、签名与 Release 打包脚本 |

## 开源协议

本项目基于 [GNU General Public License v3.0](LICENSE) 开源。
