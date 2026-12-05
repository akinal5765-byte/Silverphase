# Silverphase 1.4.6 · 版本准备 / Version preparation

**简体中文** · [English](#english)

这是一份开发记录，不是发布说明。macOS 和 iOS/iPadOS 的目标版本均为 **1.4.6**；公开下载页、商店版本和既往发行记录不作同义替换。

| 平台 | 源码目标 | 核对点 |
| --- | --- | --- |
| macOS | 1.4.6，构建 9 | 桌面工程生成器是版本来源；生成工程及打包后 plist 应一致。 |
| iOS / iPadOS | 1.4.6，构建 14 | 主 App plist 是版本来源；生成工程为两个相机扩展同步版本。App Store 应用与扩展标识不变。 |

胶片瑕疵仍是实验用途。移植沿用 macOS 的独立分组：灰尘与毛发对应扫描洁净度，划痕对应过片方向，重生成只改本次编辑的随机种子。两个正式构建都带同一套 324 枚合并素材（90 灰尘、144 纤维、90 划痕）。新编辑仅用合并库；扩大选材不提高灰尘密度。上一轮 293 枚测试库存档可按原样重放；更早的 374 枚本地配方仍需含该原库的测试包。瑕疵默认关闭。

移植后分别验证小屏和宽屏布局、预览及最终尺寸导出、裁切／旋转、保存后重开、iPhone / iPad 的可用边界，以及效果关闭时原来的输出路径。不把编译或模拟器结果写成已通过真机验证。本记录未授权合并、发版或提交 App Store。

## English

[简体中文](#silverphase-146--版本准备--version-preparation) · **English**

This is a development record, not release notes. The target version for macOS, iOS, and iPadOS is **1.4.6**. The source version is not a statement about what is available on the website or in the App Store.

| Platform | Source target | Check |
| --- | --- | --- |
| macOS | 1.4.6, build 9 | The desktop project generator is authoritative; the generated project and the packaged plist must agree. |
| iOS / iPadOS | 1.4.6, build 14 | The app plist is authoritative; the generated project sets the same version for both camera extensions. The App Store app and extension identities are unchanged. |

Film damage remains experimental. The port follows the macOS grouping: scan cleanliness belongs under dust and fibers, transport direction under scratches, and regenerate updates the seed for the current edit. Both Release builds bundle the same unified collection: 324 screened masks (90 dust, 144 fibers, 90 scratches). New edits use only this collection. The larger selection does not increase dust density. Edits from the 293-mask test build retain their appearance; recipes from the earlier local 374-mask lab still require its original library. Film damage is off by default.

After the port, check compact and wide layouts, preview and final-size export, crop and rotation, saved edits on reopening, iPhone and iPad limitations, and the unchanged output path when the effect is off. A successful build or simulator test is not physical-device verification. Nothing here authorizes a merge, release, or App Store submission.
