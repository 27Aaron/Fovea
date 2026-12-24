<div align="center">

<h3>Temoto</h3>

<p><img src="https://raw.githubusercontent.com/27Aaron/27Aaron/main/assets/dividers/laser.svg" width="520" alt="" /></p>

<p><strong>macOS 菜单栏显示器控制工具</strong></p>

<p>DDC/CI 硬件控制 · HiDPI 与色彩模式 · 实屏边缘对齐 · 媒体键与全局信号源快捷键</p>

<p>
  <a href="https://github.com/27Aaron/Temoto/actions/workflows/ci.yml"><picture><source media="(prefers-color-scheme: dark)" srcset="https://img.shields.io/github/actions/workflow/status/27Aaron/Temoto/ci.yml?branch=main&label=CI&style=for-the-badge&logo=githubactions&logoColor=F2F2F4&labelColor=1B1B1D&color=8BC799" /><source media="(prefers-color-scheme: light)" srcset="https://img.shields.io/github/actions/workflow/status/27Aaron/Temoto/ci.yml?branch=main&label=CI&style=for-the-badge&logo=githubactions&logoColor=2B2A2C&labelColor=F7F2EE&color=3D8051" /><img alt="CI Status" src="https://img.shields.io/github/actions/workflow/status/27Aaron/Temoto/ci.yml?branch=main&label=CI&style=for-the-badge&logo=githubactions&logoColor=2B2A2C&labelColor=F7F2EE&color=3D8051" /></picture></a>
  <a href="#下载与安装"><picture><source media="(prefers-color-scheme: dark)" srcset="https://img.shields.io/badge/macOS-14.0%2B-F29A94?style=for-the-badge&logo=apple&logoColor=F2F2F4&labelColor=1B1B1D" /><source media="(prefers-color-scheme: light)" srcset="https://img.shields.io/badge/macOS-14.0%2B-CE514F?style=for-the-badge&logo=apple&logoColor=2B2A2C&labelColor=F7F2EE" /><img alt="macOS 14.0+" src="https://img.shields.io/badge/macOS-14.0%2B-CE514F?style=for-the-badge&logo=apple&logoColor=2B2A2C&labelColor=F7F2EE" /></picture></a>
  <a href="#构建与打包"><picture><source media="(prefers-color-scheme: dark)" srcset="https://img.shields.io/badge/arch-arm64%20%7C%20x86__64-F29A94?style=for-the-badge&logo=macos&logoColor=8BC799&labelColor=1B1B1D" /><source media="(prefers-color-scheme: light)" srcset="https://img.shields.io/badge/arch-arm64%20%7C%20x86__64-CE514F?style=for-the-badge&logo=macos&logoColor=3D8051&labelColor=F7F2EE" /><img alt="arch arm64 | x86_64" src="https://img.shields.io/badge/arch-arm64%20%7C%20x86__64-CE514F?style=for-the-badge&logo=macos&logoColor=3D8051&labelColor=F7F2EE" /></picture></a>
  <a href="https://www.swift.org"><picture><source media="(prefers-color-scheme: dark)" srcset="https://img.shields.io/badge/lang-Swift-F29A94?style=for-the-badge&logo=swift&logoColor=F2C478&labelColor=1B1B1D" /><source media="(prefers-color-scheme: light)" srcset="https://img.shields.io/badge/lang-Swift-CE514F?style=for-the-badge&logo=swift&logoColor=B8781C&labelColor=F7F2EE" /><img alt="lang Swift" src="https://img.shields.io/badge/lang-Swift-CE514F?style=for-the-badge&logo=swift&logoColor=B8781C&labelColor=F7F2EE" /></picture></a>
  <a href="LICENSE"><picture><source media="(prefers-color-scheme: dark)" srcset="https://img.shields.io/badge/license-GPL--3.0-F29A94?style=for-the-badge&logo=opensourceinitiative&logoColor=84CCCA&labelColor=1B1B1D" /><source media="(prefers-color-scheme: light)" srcset="https://img.shields.io/badge/license-GPL--3.0-CE514F?style=for-the-badge&logo=opensourceinitiative&logoColor=2E8088&labelColor=F7F2EE" /><img alt="GPL-3.0 License" src="https://img.shields.io/badge/license-GPL--3.0-CE514F?style=for-the-badge&logo=opensourceinitiative&logoColor=2E8088&labelColor=F7F2EE" /></picture></a>
</p>

[核心特性](#核心特性) &nbsp;·&nbsp; [下载与安装](#下载与安装) &nbsp;·&nbsp; [操作指南](#操作指南) &nbsp;·&nbsp; [权限与兼容性](#权限与兼容性) &nbsp;·&nbsp; [构建与打包](#构建与打包) &nbsp;·&nbsp; [目录结构](#目录结构)

</div>

## 核心特性

- **亮度、夜间调光与软熄屏**：内置与 Apple 显示器使用原生 DisplayServices，外接显示器经 DDC/CI（Apple Silicon `IOAVService` / Intel I2C）直接调节硬件亮度，不支持 DDC 时自动回退 Gamma 软件调光；支持低于 0% 夜间软件调光，以及外接屏长按亮度减 3 秒零亮度软熄屏（轻按亮度键即唤醒）。
- **硬件音量、输入源与全局快捷键**：支持外接显示器 DDC/CI 硬件音量调节、一键静音与 CoreAudio 默认输出协同；支持切换 HDMI / DisplayPort / USB-C 输入源、自定义 VCP `0x60` 端口码，以及**免辅助功能权限**的全局信号源切换快捷键。
- **HiDPI 与分辨率管理**：列出可用及隐藏缩放分辨率与刷新率（含 VRR）；支持写入 `/Library/Displays/Contents/Resources/Overrides/` 开启原生 HiDPI 并支持软重连，或通过虚拟显示器免重启开启 HiDPI 镜像且保持多屏原有排列位置。
- **色彩模式与 GPU 抖色**：按当前时序切换位深（8-bit / 10-bit）、RGB / YCbCr 编码、全/有限范围与 SDR / HDR10；开启自动设定保护后，热插拔重连或切换分辨率自动多轮恢复；Apple Silicon 支持硬件 GPU 抖色开关。
- **实屏光学边缘对齐**：零辅助功能权限，在接缝两侧渲染厘米标尺、跨屏激光引导线与双侧高亮取景框；支持蓝边拖拽、方向键微调、一键对齐与互换位置、多步撤销/重做、物理对角线英寸校准，以及按多屏组合自动记忆并恢复已校准坐标。
- **屏幕电源管理与防全黑保护**：支持按屏幕开关物理副屏，内置防关闭最后一块物理屏保护及合盖/唤醒无头防黑自动恢复；支持全屏编号识别浮层。
- **轻量菜单栏、诊断日志与原地更新**：纯 Swift + AppKit、零第三方依赖，常驻菜单栏不占 Dock；支持媒体键接管、悬浮 OSD、开机自启、脱敏滚动日志导出，以及应用内检查更新（自动校验 `SHA256SUMS.txt` 与代码签名身份后原地覆盖重启）。

## 下载与安装

运行环境要求 **macOS 14.0 及以上**，同时提供 Apple Silicon (`arm64`) 与 Intel (`x86_64`) 通用二进制。

1. 前往 [GitHub Releases](https://github.com/27Aaron/Temoto/releases) 下载最新版本的 `Temoto-<version>-macOS.dmg`（或 `.zip`）。
2. 将 `Temoto.app` 拖入 `/Applications` 文件夹并启动。
3. 后续更新可在「偏好设置 → 常规 → 检查更新」中一键完成原地升级。

> [!NOTE]
> 若发布包采用临时签名（未经 Apple 公证），首次打开时 macOS 可能提示“无法验证开发者”或“已损坏”。可在终端执行以下命令移除隔离属性后重新打开：
>
> ```bash
> xattr -cr /Applications/Temoto.app
> ```

## 操作指南

### 菜单栏与快捷键

| 操作 | 触发方式 | 说明 |
| --- | --- | --- |
| 打开面板 | 左键点击菜单栏图标 | 默认展开当前屏幕卡片；悬停或点击卡片切换展开项 |
| 快捷菜单 | 右键或 <kbd>Control</kbd> + 点击菜单栏图标 | 识别所有屏幕、屏幕对齐校准、刷新显示器 <kbd>⌘R</kbd>、偏好设置 <kbd>⌘,</kbd>、退出 <kbd>⌘Q</kbd> |
| 一键静音 | 点击音量滑块左侧喇叭图标 | 记忆静音前音量，再次点击恢复 |
| 调节亮度 | <kbd>F1</kbd> / <kbd>F2</kbd>（外接键盘 <kbd>F14</kbd> / <kbd>F15</kbd>） | 调节鼠标所在屏幕亮度并显示 OSD；按住 <kbd>⌥</kbd> 临时透传系统 |
| 外接屏软熄屏 | 亮度降至 `1%` 后松手，再长按亮度减 `3s` | 仅在关闭“低于 0% 夜间调光”时生效；轻按亮度键立即恢复 |
| 调节音量与静音 | <kbd>F10</kbd> / <kbd>F11</kbd> / <kbd>F12</kbd> | 默认输出为支持 DDC 的外接显示器时直接控制硬件音量 |
| 精细步进 | <kbd>⌥</kbd> + <kbd>⇧</kbd> + 亮度或音量键 | 以更小步长微调当前屏幕亮度或音量 |
| 全局信号源切换 | 「偏好设置 → 快捷键」自定义组合键 | 基于 Carbon HotKey，**无需辅助功能权限**，可作用于光标所在屏、全部外接屏或指定屏幕 |

### 屏幕对齐校准

| 操作 | 触发方式 | 说明 |
| --- | --- | --- |
| 拖拽对齐 | 拖动接缝处的蓝边 | 沿接缝移动副屏，按住 <kbd>⌥</kbd> 临时禁用磁性吸附 |
| 方向键微调 | <kbd>↑</kbd> / <kbd>↓</kbd> 或 <kbd>←</kbd> / <kbd>→</kbd> | 默认每次 `2 pt`；按住 <kbd>⌥</kbd> 为 `1 pt`，按住 <kbd>⇧</kbd> 为 `16 pt` |
| 快捷操作 | <kbd>1</kbd> / <kbd>2</kbd> / <kbd>3</kbd>、<kbd>Tab</kbd>、<kbd>Space</kbd> | 快速顶/左、居中、底/右对齐；<kbd>Tab</kbd> 切换多接缝；按住 <kbd>Space</kbd> 临时透视桌面 |
| 撤销与重做 | <kbd>⌘Z</kbd> / <kbd>⇧⌘Z</kbd> | 多步撤销与重做，控制条支持恢复已保存排列、互换位置与内联英寸校准 |
| 保存或取消 | <kbd>Return</kbd> / <kbd>Esc</kbd> | <kbd>Return</kbd> 永久写入并记忆当前多屏配置；<kbd>Esc</kbd> 放弃修改并还原原始排列 |

> [!TIP]
> 在「偏好设置 → 显示器高级」中可按显示器单独关闭 DDC、禁用或强制开启只写模式 DDC 音量、管理 VCP `0x60` 端口列表及校准物理对角线尺寸；底部支持一键「复制诊断」或「导出日志」用于问题排查。

## 权限与兼容性

- **辅助功能**：仅在开启键盘亮度键或音量键接管时需要，可在「偏好设置 → 快捷键」查看状态并跳转系统设置授权；菜单栏控制、全局信号源快捷键与屏幕对齐校准均无需辅助功能权限。
- **管理员密码**：仅在开启或移除原生 HiDPI Override 时通过系统授权窗口写入 `/Library/Displays/Contents/Resources/Overrides/`（采用临时文件原子替换并保留原有键值）；虚拟屏 HiDPI 镜像、亮度、音量、信号源与色彩模式控制均无需管理员权限。
- **私有框架兼容性**：部分硬件特性（Apple Silicon DDC `IOAVService`、虚拟显示器、`CADisplay` 色彩模式、SkyLight 显示开关）依赖 macOS 私有接口，已在 macOS 14+ 验证；若在未来的 macOS 大版本遇到异常，欢迎附带「导出日志」提交 [Issue](https://github.com/27Aaron/Temoto/issues)。

## 构建与打包

从源码编译与运行测试需要完整版 Xcode（macOS 14.0+ SDK）。

```bash
./scripts/build-app.sh              # 构建当前架构 Release .app（输出至 dist/Temoto.app）
./scripts/build-app.sh --universal  # 构建 arm64 + x86_64 通用二进制 .app
./scripts/install-app.sh            # 构建并原子替换安装至 /Applications/Temoto.app
./scripts/build-dmg.sh --universal  # 构建并打包通用二进制 .dmg
./scripts/package-release.sh        # 打包通用二进制 .zip + .dmg + SHA256SUMS.txt
```

<details>
<summary>展开校验、测试、签名与开发命令</summary>

若 `xcode-select` 默认指向 Command Line Tools，先指定 `DEVELOPER_DIR`：

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./scripts/lint.sh                   # 静态与架构策略校验
./scripts/lint.sh --full            # 完整校验 + 单元测试 + 双架构编译
swift build                         # 编译 Debug 版本
swift test                          # 运行全部单元测试
swift build --arch x86_64           # 交叉编译 Intel 架构
./scripts/setup-signing.sh local-cert  # 创建本地自签名证书以保留辅助功能授权
```

</details>

## 目录结构

| 路径 | 说明 |
| --- | --- |
| [`Sources/CTemotoBridge/`](Sources/CTemotoBridge/) | CoreGraphics、SkyLight 与 ARM64 `IOAVService` C/ObjC 桥接声明 |
| [`Sources/TemotoCore/`](Sources/TemotoCore/) | 共享数据模型、DDC/CI 与音频控制、HiDPI / 虚拟屏 / 色彩模式 / 对齐引擎与自动更新 |
| [`Sources/Temoto/`](Sources/Temoto/) | 菜单栏面板、胶囊滑块、悬浮 OSD、实屏对齐叠加层与偏好设置窗口 |
| [`Tests/TemotoCoreTests/`](Tests/TemotoCoreTests/) | 核心协议、HiDPI、对齐几何、日志更新与架构守卫单元测试 |
| [`scripts/`](scripts/) | 静态校验（`lint.sh`）、图标生成、签名配置、`.app` / `.dmg` / Release 打包脚本 |
| [`Resources/`](Resources/) | `Info.plist` 与应用图标 `AppIcon.icns` |

## 开源协议

本项目基于 [GNU General Public License v3.0](LICENSE) 开源。
