# Temoto

macOS 菜单栏显示器控制工具（纯 Swift + AppKit，GPLv3 许可），支持 Apple Silicon 与 Intel Mac。

## 功能

- **亮度控制**：支持内置/Apple 原生亮度、外接显示器 DDC/CI 硬件亮度、软件调光与低于 0% 夜间调光。
- **音量控制**：支持外接显示器 DDC/CI 音量与静音，并与系统音频协同。
- **信号源切换**：通过 DDC/CI 切换 HDMI、DisplayPort、USB-C 等外接显示器输入源。
- **HiDPI 与分辨率**：列出可用及隐藏缩放分辨率与刷新率（含 VRR）；支持原生 HiDPI Override 配置与免重启虚拟屏 HiDPI 镜像。
- **色彩模式与 GPU 抖色**：按当前时序切换位深（8-bit / 10-bit）、RGB/YCbCr 编码、全/有限范围与 SDR/HDR10；支持自动设定保护及 Apple Silicon GPU 抖色开关。
- **屏幕对齐校准**：实屏光学边缘标尺、跨屏激光引导线与蓝边拖拽/方向键微调，零辅助功能权限校准多屏相对位置。
- **快捷键与 OSD**：可选接管键盘亮度键（作用于鼠标所在屏幕）与音量键，配合悬浮 OSD 显示状态；支持开机自启与诊断信息复制。

## 系统要求

- macOS 14.0 及以上
- Apple Silicon (`arm64`) 或 Intel (`x86_64`)

## 构建、校验与打包

运行单元测试需要完整版 Xcode；如 `xcode-select` 默认指向 Command Line Tools，先设置 `DEVELOPER_DIR`：

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./scripts/lint.sh           # 静态与架构策略校验
./scripts/lint.sh --full    # 完整校验 + 单元测试 + 双架构编译
swift build
swift test
```

打包 `.app` 与 `.dmg`（输出位于 `dist/`）：

```bash
./scripts/build-app.sh              # 当前架构 Release .app
./scripts/build-app.sh --universal  # arm64 + x86_64 通用二进制 .app
./scripts/build-dmg.sh              # 打包 .dmg
./scripts/build-dmg.sh --universal  # 构建并打包通用二进制 .dmg
```

## 权限说明

- **辅助功能**：仅在开启接管键盘亮度键或音量键时需要，可在「偏好设置 → 快捷键」中跳转授权；屏幕对齐校准无需辅助功能权限。
- **管理员密码**：仅在写入或移除 `/Library/Displays/Contents/Resources/Overrides/` 的原生 HiDPI 配置时需要；其余功能均无需管理员权限。

## 许可协议

本项目采用 [GNU General Public License v3.0](LICENSE) 开源许可协议。
