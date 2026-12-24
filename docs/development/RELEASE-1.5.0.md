# Silverphase 1.5.0

[简体中文](#简体中文) · [English](#english)

## 简体中文

**macOS、iPhone 和 iPad · 发版准备中。** 以下是相对于 1.4.6 的源码变化，不代表 GitHub 安装包、App Store 或 TestFlight 已更新。[现有下载渠道](../BINARY-RELEASES.zh-CN.md)

- **同一张底片，三种处理方式。** 在「暗房 → 成像工艺」选择「光学印放」，可以换相纸、调印相曝光和滤色；选择「数字冲扫（实验）」，则直接把显影后的负片转成正像，相纸与放大机设置不参与。若想保留负像（包括片基色罩），选「胶片直扫」。反转片始终直接扫描，不经过相纸。
- **先冲扫，再调色。** 八色 HSL 可按色带分别调整色相、饱和度和明度；三向色轮分别处理阴影、中间调和高光。只想提一点暗淡的颜色，用「自然饱和度」；要调整整张的浓淡，用「饱和度」。三组工具可独立关闭而不丢数值，不改变胶片或相纸配置，也不作用于 Cineon DI。
- **把编辑留给下一张。** 在「预设…」里把当前照片的编辑保存为具名预设，之后可按名称搜索，应用到一张照片或一组选片，并可撤销。预设保存在本机，复用的是可兼容的编辑设置，不是导出的文件格式或尺寸。
- **RAW 输入。** 在 macOS、iOS 或 iPadOS 27 及以上，只有 Apple 为当前文件提供 RAW 9 解码器（含 DNG 变体）时才优先使用；未提供或尝试失败时使用系统默认解码。RAW 局部对比度可独立于锐化开关，默认关闭。缩略图和相机预览亮度匹配会区分实际解码器与设置。该变化不扩大 Apple 支持的机型范围，也不保证每张照片都有可见差异。
- **iPhone 和 iPad。** 在图库中可导出原始文件，不必先显影成 JPEG。支持可变光圈的拍摄格式可用光圈优先。编辑时减少滑尺拖动触发的重复预览，松手不再播放吸附回弹动画；两端也减少了多选和批量处理中的重复工作。

最低系统仍为 Apple Silicon Mac 上的 macOS 15，或 iOS／iPadOS 18。RAW 9 的系统要求不是应用的最低要求。[macOS 指南](../../modern_UI/Spektrafilm/README.md) · [iOS／iPadOS 指南](../../ios/README.zh-CN.md)

## English

**macOS, iPhone and iPad · Release in preparation.** These are source changes since 1.4.6, not an announcement that a new GitHub installer, App Store version or TestFlight build is available. [Current download channels](../BINARY-RELEASES.md)

- **One negative, three ways to finish it.** In **Darkroom → Imaging Process**, choose **Optical Print** to change paper, print exposure and filtration. **Digital Scan (Beta)** makes a positive from the developed negative without using paper or enlarger settings. Choose **Direct Film Scan** to keep a negative image, including any film mask. Reversal stocks are always scanned directly.
- **Grade after printing or scanning.** Eight-band HSL adjusts hue, saturation and lightness by color. Three-way wheels let you tint shadows, midtones and highlights independently. Vibrance favors muted colors; Saturation affects the whole image. You can bypass each tool without losing its settings. Grading leaves material profiles alone and does not affect Cineon DI.
- **Reuse an edit.** Open **Presets…** to save a named preset from the current photo. Find it by name, apply it to one photo or a selection, and undo the application if needed. Edit presets live on the device and reuse compatible settings; they do not set the export format or size.
- **RAW input.** On macOS, iOS or iPadOS 27 and later, Silverphase prefers Apple RAW 9 (including its DNG variant) only when Apple offers it for the file. If unavailable or the attempt fails, the app uses the system default. RAW local contrast is independent of sharpening and is off by default. Thumbnails and camera-preview brightness matching take the actual decoder and settings into account. This does not add unsupported cameras or guarantee a visible change in every photo.
- **iPhone and iPad.** Export originals from the library without first rendering a JPEG. Aperture-priority capture is available on formats that support a variable aperture. Dragging an editing ruler requests fewer redundant previews, and releasing it no longer triggers a positional snap-back animation. Both hosts also avoid redundant work on selections and batch operations.

Minimum requirements remain macOS 15 on Apple silicon, or iOS/iPadOS 18. The higher OS requirement applies to RAW 9, not the app. [macOS guide](../../modern_UI/Spektrafilm/README.en.md) · [iOS/iPadOS guide](../../ios/README.md)
