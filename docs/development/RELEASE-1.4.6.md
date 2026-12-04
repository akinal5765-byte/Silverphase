# Silverphase 1.4.6 · macOS 版本准备 / macOS version preparation

**简体中文** · [English](#english)

此 PR 将 macOS 的源码版本推进到 **1.4.6（构建 9）**。桌面工程生成器是版本来源，生成工程与实际测试包版本一致。已发布版本、下载链接及发行记录不变。

胶片瑕疵只在明确启用实验功能并加入本地素材的 Mac 测试包中提供。普通构建不随版本推进开放控件或打包实验素材。[实验说明](FILM-DAMAGE.zh-CN.md) · [全片幅观感与导出验收](FILM-DAMAGE-CALIBRATION.zh-CN.md)。

此 PR 不改 iOS。iOS/iPadOS 同样计划使用 1.4.6，实验移植和版本设置会进入独立 PR，再验证窄屏和宽屏界面、预览／导出、方向与裁切、重开旧配方以及普通构建的行为。

## English

[简体中文](#silverphase-146--macos-版本准备--macos-version-preparation) · **English**

This PR updates the macOS source to **1.4.6 (build 9)**. The desktop project generator is authoritative. The generated project and the local test bundle use the same version. Published versions, download links, and release records are unchanged.

Film damage is present only in Mac test builds that explicitly opt into the lab and supply local materials. The version bump does not enable the feature or package lab materials in ordinary builds. See the [lab guide](FILM-DAMAGE.md) and [whole-frame and export checks](FILM-DAMAGE-CALIBRATION.md).

This PR does not change iOS. iOS and iPadOS are also targeting 1.4.6, but the lab port and version settings belong in their own PR. Its checks include compact and wide layouts, preview and export, orientation and cropping, reopening older recipes, and ordinary builds.
