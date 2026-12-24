<div align="center">

<h3>Temoto</h3>

<p><img src="https://raw.githubusercontent.com/27Aaron/27Aaron/main/assets/dividers/laser.svg" width="520" alt="" /></p>

<p><strong>macOS 菜单栏显示器控制工具</strong></p>

<p>DDC/CI 硬件控制 · HiDPI 与色彩模式 · 实屏边缘对齐 · 媒体键接管</p>

<p>
  <a href="#构建与打包"><picture><source media="(prefers-color-scheme: dark)" srcset="https://img.shields.io/badge/macOS-14.0%2B-F29A94?style=for-the-badge&logo=apple&logoColor=F2F2F4&labelColor=1B1B1D" /><source media="(prefers-color-scheme: light)" srcset="https://img.shields.io/badge/macOS-14.0%2B-CE514F?style=for-the-badge&logo=apple&logoColor=2B2A2C&labelColor=F7F2EE" /><img alt="macOS 14.0+" src="https://img.shields.io/badge/macOS-14.0%2B-CE514F?style=for-the-badge&logo=apple&logoColor=2B2A2C&labelColor=F7F2EE" /></picture></a>
  <a href="#构建与打包"><picture><source media="(prefers-color-scheme: dark)" srcset="https://img.shields.io/badge/arch-arm64%20%7C%20x86__64-F29A94?style=for-the-badge&logo=macos&logoColor=8BC799&labelColor=1B1B1D" /><source media="(prefers-color-scheme: light)" srcset="https://img.shields.io/badge/arch-arm64%20%7C%20x86__64-CE514F?style=for-the-badge&logo=macos&logoColor=3D8051&labelColor=F7F2EE" /><img alt="arch arm64 | x86_64" src="https://img.shields.io/badge/arch-arm64%20%7C%20x86__64-CE514F?style=for-the-badge&logo=macos&logoColor=3D8051&labelColor=F7F2EE" /></picture></a>
  <a href="https://www.swift.org"><picture><source media="(prefers-color-scheme: dark)" srcset="https://img.shields.io/badge/lang-Swift-F29A94?style=for-the-badge&logo=swift&logoColor=F2C478&labelColor=1B1B1D" /><source media="(prefers-color-scheme: light)" srcset="https://img.shields.io/badge/lang-Swift-CE514F?style=for-the-badge&logo=swift&logoColor=B8781C&labelColor=F7F2EE" /><img alt="lang Swift" src="https://img.shields.io/badge/lang-Swift-CE514F?style=for-the-badge&logo=swift&logoColor=B8781C&labelColor=F7F2EE" /></picture></a>
  <a href="LICENSE"><picture><source media="(prefers-color-scheme: dark)" srcset="https://img.shields.io/badge/license-GPL--3.0-F29A94?style=for-the-badge&logo=opensourceinitiative&logoColor=84CCCA&labelColor=1B1B1D" /><source media="(prefers-color-scheme: light)" srcset="https://img.shields.io/badge/license-GPL--3.0-CE514F?style=for-the-badge&logo=opensourceinitiative&logoColor=2E8088&labelColor=F7F2EE" /><img alt="GPL-3.0 License" src="https://img.shields.io/badge/license-GPL--3.0-CE514F?style=for-the-badge&logo=opensourceinitiative&logoColor=2E8088&labelColor=F7F2EE" /></picture></a>
</p>

[核心特性](#核心特性) &nbsp;·&nbsp; [操作指南](#操作指南) &nbsp;·&nbsp; [权限说明](#权限说明) &nbsp;·&nbsp; [构建与打包](#构建与打包) &nbsp;·&nbsp; [目录结构](#目录结构)

</div>

## 核心特性

- **亮度与夜间调光**：内置与 Apple 显示器使用原生 DisplayServices，外接显示器经 DDC/CI（Apple Silicon `IOAVService` / Intel I2C）直接调节硬件亮度，不支持 DDC 时自动回退 Gamma 软件调光；支持开启低于 0% 夜间软件调光。
- **硬件音量与输入源**：支持外接显示器 DDC/CI 硬件音量调节、滑块左侧一键静音及 CoreAudio 输出协同；可直接切换 HDMI、DisplayPort、USB-C 等输入信号源。
- **HiDPI 与分辨率管理**：列出可用及隐藏缩放分辨率与刷新率（含 VRR）；支持写入 `/Library/Displays/Contents/Resources/Overrides/` 开启原生 HiDPI，或通过虚拟显示器免重启开启 HiDPI 镜像并保持多屏原有排列位置。
- **色彩模式与 GPU 抖色**：按当前时序切换位深（8-bit / 10-bit）、RGB / YCbCr 编码、全/有限范围与 SDR / HDR10；开启自动设定保护后，热插拔重连或切换分辨率自动多轮恢复；Apple Silicon 支持硬件 GPU 抖色开关。
- **实屏光学边缘对齐**：零辅助功能权限，在各屏边缘渲染毫米标尺、跨屏激光引导线与当前屏取景框焦点；支持蓝边拖拽、方向键微调、一键对齐与互换位置，松手同步生效并补偿光标位置。
- **轻量菜单栏与媒体键**：零第三方依赖，常驻菜单栏不占 Dock；面板默认展开当前活动卡片并保持稳定高度，支持接管亮度/音量键、悬浮 OSD 与开机自启。

## 操作指南

### 菜单栏与快捷键

| 操作 | 触发方式 | 说明 |
| --- | --- | --- |
| 打开面板 | 左键点击菜单栏图标 | 默认展开当前屏幕卡片；悬停或点击卡片切换展开项 |
| 快捷菜单 | 右键或 <kbd>Control</kbd> + 点击菜单栏图标 | 屏幕对齐校准、刷新显示器 <kbd>⌘R</kbd>、偏好设置 <kbd>⌘,</kbd>、退出 <kbd>⌘Q</kbd> |
| 一键静音 | 点击音量滑块左侧喇叭图标 | 记忆静音前音量，再次点击恢复 |
| 调节亮度 | <kbd>F1</kbd> / <kbd>F2</kbd>（外接键盘 <kbd>F14</kbd> / <kbd>F15</kbd>） | 调节鼠标所在屏幕亮度并显示 OSD |
| 调节音量与静音 | <kbd>F10</kbd> / <kbd>F11</kbd> / <kbd>F12</kbd> | 默认输出为支持 DDC 的外接显示器时直接控制硬件音量 |
| 精细步进 | <kbd>⌥</kbd> + <kbd>⇧</kbd> + 亮度或音量键 | 以更小步长微调当前屏幕亮度或音量 |

### 屏幕对齐校准

| 操作 | 触发方式 | 说明 |
| --- | --- | --- |
| 拖拽对齐 | 拖动接缝处的蓝边 | 沿接缝移动副屏，按住 <kbd>⌥</kbd> 临时禁用磁性吸附 |
| 方向键微调 | <kbd>↑</kbd> / <kbd>↓</kbd> 或 <kbd>←</kbd> / <kbd>→</kbd> | 默认每次 `2 pt`；按住 <kbd>⌥</kbd> 为 `1 pt`，按住 <kbd>⇧</kbd> 为 `16 pt` |
| 快速操作 | 底部控制条 | 提供顶/左对齐、居中、底/右对齐、互换位置、还原初始排列及多接缝切换 |
| 保存或取消 | <kbd>Return</kbd> / <kbd>Esc</kbd> | <kbd>Return</kbd> 永久写入并退出；<kbd>Esc</kbd> 放弃修改并还原原始排列 |

> [!TIP]
> 在「偏好设置 → 显示器高级」中可按显示器单独关闭 DDC、禁用音量控制或强制开启只写模式 DDC 音量，底部支持一键复制硬件与状态诊断信息。

## 权限说明

- **辅助功能**：仅在开启键盘亮度键或音量键接管时需要，可在「偏好设置 → 快捷键」查看状态并跳转系统设置授权；菜单栏控制与屏幕对齐校准无需辅助功能权限。
- **管理员密码**：仅在开启或移除原生 HiDPI Override 时通过系统授权窗口写入 `/Library/Displays/Contents/Resources/Overrides/`（采用临时文件原子替换并保留原有键值）；虚拟屏 HiDPI 镜像、亮度、音量、信号源与色彩模式控制均无需管理员权限。

## 构建与打包

运行环境要求 **macOS 14.0 及以上**，支持 Apple Silicon (`arm64`) 与 Intel (`x86_64`)。从源码编译与运行测试需要完整版 Xcode。

```bash
./scripts/build-app.sh              # 构建当前架构 Release .app（输出至 dist/Temoto.app）
./scripts/build-app.sh --universal  # 构建 arm64 + x86_64 通用二进制 .app
./scripts/build-dmg.sh              # 打包压缩镜像（输出至 dist/Temoto.dmg）
./scripts/build-dmg.sh --universal  # 构建并打包通用二进制 .dmg
```

<details>
<summary>展开校验、测试与开发命令</summary>

若 `xcode-select` 默认指向 Command Line Tools，先指定 `DEVELOPER_DIR`：

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./scripts/lint.sh           # 静态与架构策略校验
./scripts/lint.sh --full    # 完整校验 + 单元测试 + 双架构编译
swift build                 # 编译 Debug 版本
swift test                  # 运行全部单元测试
swift build --arch x86_64   # 交叉编译 Intel 架构
```

</details>

## 目录结构

| 路径 | 说明 |
| --- | --- |
| [`Sources/CTemotoBridge/`](Sources/CTemotoBridge/) | CoreGraphics、SkyLight 与 ARM64 `IOAVService` C/ObjC 桥接声明 |
| [`Sources/TemotoCore/`](Sources/TemotoCore/) | 共享数据模型、DDC/CI 与音频控制、HiDPI / 虚拟屏 / 色彩模式 / 对齐引擎 |
| [`Sources/Temoto/`](Sources/Temoto/) | 菜单栏面板、胶囊滑块、悬浮 OSD、实屏对齐叠加层与偏好设置窗口 |
| [`Tests/TemotoCoreTests/`](Tests/TemotoCoreTests/) | 核心协议、HiDPI、对齐几何与架构守卫单元测试 |
| [`scripts/`](scripts/) | 静态校验（`lint.sh`）、图标生成、`.app` 组装与 `.dmg` 打包脚本 |
| [`Resources/`](Resources/) | `Info.plist` 与应用图标 `AppIcon.icns` |

## 开源协议

本项目基于 [GNU General Public License v3.0](LICENSE) 开源。
