<p align="center">
  <img src="screenshots/app-icon.png" width="112" height="112" alt="Silverphase 应用图标">
</p>

<h1 align="center">Silverphase</h1>

<p align="center">
  <strong>把照片带进暗房。</strong><br>
  面向 macOS、iPhone 和 iPad 的原生胶片工艺模拟器
</p>

<p align="center">
  简体中文 · <a href="README.en.md">English</a> ·
  <a href="https://akinal5765-byte.github.io/Silverphase/">官网</a> · <a href="#下载">下载</a> · <a href="#也试试-layerlight">Layerlight</a> · <a href="#效果案例">效果案例</a> · <a href="#胶片封面">胶片封面</a> · <a href="#编辑流程">编辑流程</a> ·
  <a href="#版本记录">版本记录</a> · <a href="docs/README.zh-CN.md">文档</a>
</p>

Silverphase 是一间在设备上运行的**开源数字暗房**，适用于 **macOS、iPhone 和 iPad**。

**macOS 1.5.2 · iOS／iPadOS 1.5.4。** 双端新增 5 款 Negs 实验电影印片并优化 RAW 白平衡预览与原片亮度匹配；桌面版支持拖入照片追加当前序列，移动版重新设计拍摄控制和状态栏。[macOS 1.5.2](modern_UI/Spektrafilm/releases/1.5.2.md) · [iOS 1.5.4](ios/releases/1.5.4.md)

### 同一张底片，两种相纸

同一张荷花的 **Portra 400** 模拟底片，分别印到 **Portra Endura** 和 **Supra Endura**。相纸变了，底片和印相曝光设定不变。左边是 Apple 解码、未经过胶片模拟的 RAW 参考；下排是同位置的细节。

[![荷花的 RAW 参考、两种模拟印相和同位置裁切](docs/showcase/01-paper-study.png)](docs/showcase/01-paper-study.png)

## 下载

| 平台 | 下载入口 | 系统要求 |
|---|---|---|
| macOS | [1.5.2（构建 13）](https://github.com/akinal5765-byte/Silverphase/releases/tag/macos-v1.5.2) · Apple Silicon DMG | macOS 15 或更高 |
| iPhone／iPad | [App Store](https://apps.apple.com/app/id6829987567) · [TestFlight 测试版](https://testflight.apple.com/join/uwY3ZYJp) | iOS／iPadOS 18 或更高 |

macOS 可在「设置 → 软件更新」检查新版。GitHub DMG 使用 ad-hoc 签名，未经 Apple 公证。[安装与校验指南](docs/BINARY-RELEASES.zh-CN.md)

iPhone 和 iPad 的可安装版本以 App Store 和 TestFlight 各自显示为准。

## 也试试 Layerlight

<table>
  <tr>
    <td width="112" align="center"><a href="https://apps.apple.com/cn/app/layerlight-hdr-photo-editor/id6756343255"><img src="screenshots/related-apps/layerlight-icon.png" width="96" height="96" alt="Layerlight 应用图标"></a></td>
    <td>
      <strong>Layerlight · 手机照片调光</strong><br>
      同一作者开发的独立闭源应用，适用于 iPhone 与 iPad。可免费下载，部分功能由付费 Pro 解锁。
      <p>几步把日常照片的光调到顺眼，还能和原图对比。兼容设备与系统上也可以编辑摄影风格。</p>
      <a href="https://apps.apple.com/cn/app/layerlight-hdr-photo-editor/id6756343255"><strong>在 App Store 查看与下载 →</strong></a> · <a href="https://www.youtube.com/shorts/F1xEDz2V0ms">观看 27 秒演示</a>
    </td>
  </tr>
</table>

Layerlight 的应用与图标保留其独立权利，不适用 Silverphase 的开源许可。图标来源见[相关应用素材说明](screenshots/related-apps/README.md)。

## 效果案例

### 800T 夜景：招牌的光晕，路面的颗粒

[![CineStill 800T 便利店夜景和未经放大的 1:1 细节](docs/showcase/03-800t-night.png)](docs/showcase/03-800t-night.png)

CineStill 800T 搭配 Kodak Vision 2383。整张夜景以 **7008 × 4672 像素**渲染，招牌边缘和路面的局部直接从渲染像素提取，未放大或额外锐化。颗粒与光晕是模拟工艺本身的一部分。

### 胶片灰尘与划痕 · 1.4.6 实验预览

胶片瑕疵是独立于画面颗粒的实验效果。macOS 1.4.6 已在「扫描／输出」加入这个实验功能。灰尘与毛发、划痕可分别开启，默认都关闭。iPhone 和 iPad 的公开版以 App Store 为准。

[324 枚复筛素材](assets/film-damage/unified-20261205/manifest.json) 由旧库通过复筛的素材与后续批次合并而成，已随 macOS 1.4.6 内置，无需联网下载。

**同一张实拍，瑕疵开关。** 左边关闭灰尘、纤维和划痕，右边开启；胶片、构图与颗粒不变。留意蓝天中的细小痕迹。

[![蓝天下的红檐：左边关闭瑕疵，右边开启](docs/site/gallery/film-damage-photo-compare.webp)](docs/site/gallery/film-damage-photo-compare.webp)

[去官网拖动对比](https://akinal5765-byte.github.io/Silverphase/#film-damage)

**135 黑底局部。** 左边只开灰尘与纤维，右边只开划痕。两张是 6000 × 4000 测试渲染的不同部位，各截取 1200 × 800 像素；同宽显示相当于整张的 5 倍。这是渲染，不是实扫。

[![135 黑底原生局部：左侧灰尘与纤维，右侧较长的横向划痕](docs/site/gallery/film-damage-black-compare.webp)](docs/site/gallery/film-damage-black-compare.webp)

[查看整张 135 黑底测试图](docs/site/gallery/film-damage-black-effect.webp) · [样片、配方与来源](docs/showcase/README.zh-CN.md#film-damage-preview)

**素材单例。** 从早期 Mac 实验素材库挑出灰尘、毛发与纤维、过片划痕各 6 个。下图把它们分别放大，方便看轮廓与虚实；不表示它们在成片里的大小或明暗，也不是这次复筛后的全套素材。

[![胶片瑕疵素材单例：灰尘与碎屑、毛发与纤维、过片划痕各六例](docs/showcase/05-film-damage-material-study.webp)](docs/showcase/05-film-damage-material-study.webp)

<details>
<summary>展开看三款胶片样片、135 片边和材料库封面</summary>

**三个场景，三款胶片。** Portra 400 荷花、Acros II 白鸟、CineStill 800T 便利店。三个案例各有配方，不是同一场景换胶片的对比。

[![三款模拟胶片的成片：Portra 400、Acros II 和 CineStill 800T](docs/showcase/02-film-studies.png)](docs/showcase/02-film-studies.png)

**画幅之外。** Silverphase 渲染 135 片边的齿孔、边码与帧号，不是在画面外贴一层边框。旁边四张是历史存档；新版封面见下方展廊。

[![Silverphase 渲染的 135 片边和应用材料库封面](docs/showcase/04-film-edge-covers.png)](docs/showcase/04-film-edge-covers.png)

</details>

编号 01–04 的四张展示卡均为 **2560 × 1600（16:10）**；点击可看原尺寸。画面为软件模拟，不是实体相纸扫描；所用 RAW 不随仓库分发。[配方、照片来源与授权范围](docs/showcase/README.md) · [桌面界面存档](screenshots/current/README.md) · [iPhone 布局存档](screenshots/ios/2026-11-02/README.md)

## 胶片封面

从新版材料库挑了八张封面，涵盖日光型、灯光型和彩色与黑白胶片。它们是 Silverphase 为选片界面制作的插画，不是零售包装扫描。点击可查看大图。

<table>
  <tr>
    <td width="25%" align="center"><a href="docs/site/covers/portra-400.webp"><img src="docs/site/covers/portra-400.webp" width="220" alt="Kodak Portra 400"></a><br><sub>Kodak Portra 400</sub></td>
    <td width="25%" align="center"><a href="docs/site/covers/reala-100.webp"><img src="docs/site/covers/reala-100.webp" width="220" alt="Fujifilm Reala 100"></a><br><sub>Fujifilm Reala 100</sub></td>
    <td width="25%" align="center"><a href="docs/site/covers/cinestill-800t.webp"><img src="docs/site/covers/cinestill-800t.webp" width="220" alt="CineStill 800T"></a><br><sub>CineStill 800T</sub></td>
    <td width="25%" align="center"><a href="docs/site/covers/hp5-plus.webp"><img src="docs/site/covers/hp5-plus.webp" width="220" alt="Ilford HP5 Plus"></a><br><sub>Ilford HP5 Plus</sub></td>
  </tr>
  <tr>
    <td width="25%" align="center"><a href="docs/site/covers/eterna-500.webp"><img src="docs/site/covers/eterna-500.webp" width="220" alt="Fujifilm Eterna 500"></a><br><sub>Fujifilm Eterna 500</sub></td>
    <td width="25%" align="center"><a href="docs/site/covers/pro-160ns.webp"><img src="docs/site/covers/pro-160ns.webp" width="220" alt="Fujifilm Pro 160NS"></a><br><sub>Fujifilm Pro 160NS</sub></td>
    <td width="25%" align="center"><a href="docs/site/covers/vision3-250d.webp"><img src="docs/site/covers/vision3-250d.webp" width="220" alt="Kodak Vision3 250D"></a><br><sub>Kodak Vision3 250D</sub></td>
    <td width="25%" align="center"><a href="docs/site/covers/acros-ii.webp"><img src="docs/site/covers/acros-ii.webp" width="220" alt="Fujifilm Acros II"></a><br><sub>Fujifilm Acros II</sub></td>
  </tr>
</table>

## 编辑流程

照片可从文件导入；iPhone 与 iPad 也可从系统「照片」导入或在应用内拍摄。RAW 兼容性取决于 Apple 的系统解码能力。

| 编辑工具 | 用它做什么 |
|---|---|
| **拍摄** | 设定测光与曝光。支持的 RAW 还可匹配相机预览亮度、调整白平衡。 |
| **胶片** | 选择胶片、画幅和模拟强度，调整底片的显影表现。 |
| **暗房** | 用「光学印放」选择相纸和印相滤色；「数字冲扫（实验）」不经过相纸，直接把负片转为正像；「胶片直扫」保留正负极性，负片仍是负像。反转片固定直扫。 |
| **调色** | 在冲扫后的图像上，用八色 HSL、阴影／中间调／高光色轮，以及自然饱和度和饱和度微调成片。Cineon DI 不经过这一步。 |
| **胶片外观／构图** | 调整片边或裁切画面；裁切不是扫描工艺的一部分。 |

普通成片可导出为 JPEG、8 位 PNG 或 16 位 TIFF。需要后期调色时，Cineon DI 提供 16 位对数 TIFF 和配套的 ProPhoto RGB／Rec.709 视图 LUT。[输出与 DI 说明](modern_UI/Spektrafilm/README.md#图像与输出边界)

公开目录含 25 款常规胶片、52 款实验胶片（29 款 Fotufilm、23 款 Negs）和 14 款印相材料（7 款相纸、2 款柯达印片、5 款 Negs 实验电影印片）。在光学印放的「相纸」页选择「实验」即可使用新印片，原有默认搭配不变。[材料目录](modern_UI/Spektrafilm/Spektrafilm/Resources/StockCatalog.json) · [实验配置的来源与范围](license/DATA-SOURCES.md#experimental-fotufilm-profiles) · [封面提示词和出处](modern_UI/design/film-artwork/README.md)

### 只加胶片质感，不套用胶片色彩

出片的颜色已经调好了，只想加一点颗粒、光晕，或者套个片边？在编辑器的「胶片」里关掉「胶片色彩」。这样不会套用胶片或相纸的色调，颗粒、光晕和片边仍可独立调整。iPhone 和 iPad 也可在胶片选择器里选「不套用胶片色彩」。

## 各平台功能

### macOS

支持文件夹工作流、软打样和双照片半格组合。「模拟尺寸」可指定重裁切后的长边，让颗粒和光晕按目标尺寸生成。Lightroom Classic 可发送单张 JPEG 或 TIFF 副本，保存时全尺寸写回 Lightroom 登记的文件。输入保留 Lightroom 已渲染的影调。[macOS 指南](modern_UI/Spektrafilm/README.md) · [Lightroom Classic 工作流](docs/LIGHTROOM-CLASSIC.md)

### iPhone 与 iPad

可从「照片」或「文件」导入，也可直接拍摄。支持本地图库、评分与旗标、批量编辑与导出，并为常规 iPhone、iPhone Duo 和 iPad 提供各自的布局。iPhone 18 Pro 等支持硬件可变光圈的设备可在兼容拍摄格式下使用光圈优先。[iOS 指南](ios/README.zh-CN.md) · [平台控制与设备限制](ios/CONTROL-AUDIT.md) · [真实照片界面截图](screenshots/ios/2026-11-27/README.md)

## 版本记录

[1.5.0 双端版本说明](docs/development/RELEASE-1.5.0.md#简体中文)包括暗房、调色、编辑预设、Apple RAW 9 的适用条件和移动端调整。下表区分发布与源码记录；实际下载入口见[下载](#下载)。

| 版本 | 平台 | 构建 | 主要改动 | 说明 |
|---|---|---:|---|---|
| 1.5.4 | iOS / iPadOS | 33 | 拍摄控制与状态栏重设计、Duo 布局优化、Negs 实验电影印片、RAW 白平衡预览及亮度匹配优化。 | [版本说明](ios/releases/1.5.4.md) |
| 1.5.2 | macOS | 13 | 拖入照片追加当前序列、RAW 白平衡预览与亮度匹配修复、5 款 Negs 实验电影印片。 | [版本说明](modern_UI/Spektrafilm/releases/1.5.2.md) |
| 1.5.3 | iOS / iPadOS | 32 | 相机自动保存、内存调度、切回前台及中断保存恢复优化。 | [版本说明](ios/releases/1.5.3.md) |
| 1.5.2 | iOS / iPadOS | 31 | 新增 23 款 Negs 实验胶片；修复旧版 iOS 启动闪退。 | [版本说明](ios/releases/1.5.2.md) |
| 1.5.1 | macOS | 12 | 新增 23 款 Negs 实验胶片及封面、RAW 解码兼容性优化。 | [版本说明](modern_UI/Spektrafilm/releases/1.5.1.md) |
| 1.5.1 | iOS / iPadOS | 30 | 可选 Iris 图标、直出拍摄画幅、快门响应和图库预显影优化、稳定性修复。 | [版本说明](ios/releases/1.5.1.md) · [商店状态](ios/APP-STORE.zh-CN.md#ios-151-build-30) |
| 1.5.0 | macOS | 11 | 三种暗房方式、HSL、三向色轮、编辑预设、受支持的 Apple RAW 9；修复 DNG 缩放时错误裁切。 | [发布说明](https://github.com/akinal5765-byte/Silverphase/releases/tag/macos-v1.5.0) |
| 1.5.0 | iOS / iPadOS | 29 | 同步暗房与调色、RAW 9、具名预设、硬件可变光圈、稳定性修复。 | [源码记录](https://github.com/akinal5765-byte/Silverphase/commit/bb0eec7fcef9efee84dcf67bc352f3b837c89314) · [商店状态](ios/APP-STORE.zh-CN.md#ios-150-build-29) |
| 1.4.6 | macOS | 9 | 实验性胶片瑕疵：可独立添加灰尘与毛发、过片划痕。 | [发布说明](https://github.com/akinal5765-byte/Silverphase/releases/tag/macos-v1.4.6) |
| 1.4.5 | macOS | 8 | 八语界面、按项目复制编辑、可关闭胶片色彩。 | [发布说明](modern_UI/Spektrafilm/releases/1.4.5.md) |
| 1.4.5 | iOS / iPadOS | 13 | 八语界面、按项目复制编辑、常规 iPhone 可横滑切换胶片和相纸。 | [版本说明](ios/releases/1.4.5.md) · [商店状态](ios/APP-STORE.zh-CN.md#ios-145-build-13) |
| 1.4.0 | macOS | 7 | 新胶片封面、自定义片边文字、更温和的导出色域压缩。 | [发布说明](modern_UI/Spektrafilm/releases/1.4.0.md) · [迁移指南](docs/MACOS-IDENTITY-UPGRADE.md) |
| 1.4.0 | iOS / iPadOS | 12 | 独立看图页、原片对比、按格式筛选、大图库浏览优化、Duo 腰平滑动选片。 | [版本说明](ios/releases/1.4.0.md) |
| 1.3.1 | macOS | 6 | 测光和胶片曝光移到「胶片」，补齐 Fotufilm 封面与来源角标，并调整部分配置的 DIR。 | [源码与验证](modern_UI/Spektrafilm/releases/1.3.1.md) |
| 1.3.1 | iOS / iPadOS | 11 | 同步测光、胶片曝光和 Fotufilm 改动。 | [源码与验证](ios/releases/1.3.1.md) |
| 1.3.0 | macOS | 5 | 入片调整、相机预览亮度匹配、XMP 星级和共享引擎更新。 | [发布说明与 5219 验证](modern_UI/Spektrafilm/releases/1.3.0.md) |
| 1.3.0 | iOS / iPadOS | 10 | 加入入片调整、相机亮度匹配、XMP 星级和 29 款实验胶片。 | [源码与验证](ios/releases/1.3.0.md) |

[所有 GitHub 发布](https://github.com/akinal5765-byte/Silverphase/releases) · [下载安装与渠道说明](docs/BINARY-RELEASES.zh-CN.md)。

## 文档与构建

两端采用 SwiftUI 和共享 C++20／Metal 引擎。Python 用于开发脚本，应用运行在设备端。

```sh
git clone https://github.com/akinal5765-byte/Silverphase.git
cd Silverphase
export DEVELOPER_DIR=/Applications/Xcode-27.1.app/Contents/Developer

SILVERPHASE_LOCAL_MATERIALS=0 engine/build.sh bundle
SILVERPHASE_LOCAL_MATERIALS=0 xcodebuild \
  -project modern_UI/Spektrafilm/Spektrafilm.xcodeproj \
  -scheme Spektrafilm -configuration Debug -derivedDataPath build/DerivedData build
open build/DerivedData/Build/Products/Debug/Silverphase.app
```

iOS 工程、真机签名及模拟器命令见 [iOS 构建指南](ios/README.zh-CN.md)。了解应用结构和验证方式，请看[文档索引](docs/README.zh-CN.md)、[共享引擎架构](ARCHITECTURE.zh-CN.md)和[验证指南](modern_UI/Spektrafilm/VALIDATION.md)。反馈问题或参与开发，请到 [Issues](https://github.com/akinal5765-byte/Silverphase/issues) 或查看[贡献指南](CONTRIBUTING.zh-CN.md)。

## 致谢与许可

- [spektrafilm](https://github.com/andreavolpato/spektrafilm) · 感谢 Andrea Volpato 提供胶片曝光、显影和印相的物理模型，以及原始实测胶片与相纸数据。
- [SpektraLab](https://github.com/JamesQiu2005/SpektraLab) · 感谢 Hanze Qiu 将 spektrafilm 的模型发展为可交互的胶片模拟工具。Silverphase 是 SpektraLab 的独立衍生项目。
- [Negs](https://github.com/noahhaasis/negs) · 感谢 Noah Haasis 的项目，以及 [yosoyelchris](https://github.com/yosoyelchris) 为 Negs 带来的入片调整和相机亮度匹配。感谢 MUAStudio 的 [Fotufilm](https://fotufilm.com) 提供实验胶片配置来源。

[许可与署名](LICENSES.md) · [材料数据来源](license/DATA-SOURCES.md)

<details>
<summary>Silverphase 1.3.0 借鉴 Negs 的细节</summary>

- **入片调整与相机亮度匹配** · 借鉴入片影调、细节与色彩控制，以及用相机预览拟合单张 RAW 起始曝光的做法。[Negs Prep](https://github.com/noahhaasis/negs/blob/479a5674bb9d43af5c08fbd7307b367bec7bf10b/docs/prep.md) · [Negs 作者署名](https://github.com/noahhaasis/negs#credits)
- **模拟尺寸与星级导出** · 借鉴胶片模拟前的线性重采样，以及导出时将照片星级写入 `xmp:Rating` 的做法。[Negs Image Size](https://github.com/noahhaasis/negs/blob/479a5674bb9d43af5c08fbd7307b367bec7bf10b/docs/image-size.md) · [Negs 照片管理与导出](https://github.com/noahhaasis/negs#a-darkroom-in-a-window)
- **23 款 Negs 实验胶片** · 根据厂商数据表拟合的 16 款负片与 7 款反转片。在「实验」中以 Negs 角标标注。[来源和移植范围](engine/resources_product/NEGS-PROFILES-NOTICE.md)
- **29 款实验胶片** · 采用 Negs 从 MUAStudio 的 [Fotufilm](https://fotufilm.com) 转换的材料配置和部分显影、印相参数。[配置来源与许可](license/DATA-SOURCES.md#experimental-fotufilm-profiles) · [源文件与版本记录](engine/resources_product/UPSTREAM.json)
- **共享引擎校准** · 参考 Negs 对 Spektrafilm 实验模型的实现，包括 DIR 饱和响应、Hanatos 光谱窗口归一化和印相中性滤色求解。[DIR](https://github.com/noahhaasis/negs/blob/97d63aaebca9654b041211dea9eebd55dd12b878/crates/spektrafilm-model/src/couplers.rs) · [光谱适配](https://github.com/noahhaasis/negs/blob/97d63aaebca9654b041211dea9eebd55dd12b878/crates/spektrafilm-core/src/spectral_service.rs) · [印相平衡](https://github.com/noahhaasis/negs/blob/97d63aaebca9654b041211dea9eebd55dd12b878/crates/spektrafilm-core/src/print_balance.rs)
- **分阶段验证** · 参考 Negs 拆开管线逐级检查的办法，建立 Silverphase 自己的 Kodak 5219 底片、颗粒和光谱色样参考。[Negs 的验证报告](https://github.com/noahhaasis/negs/blob/479a5674bb9d43af5c08fbd7307b367bec7bf10b/docs/gpu-vs-cpu-quality.md) · [Silverphase 5219 验证](modern_UI/Spektrafilm/VALIDATION.md#5219-底片与光谱色样)

</details>

## 请我喝一杯咖啡

想提需求或反馈？欢迎到 [GitHub Issues](https://github.com/akinal5765-byte/Silverphase/issues)。 · [官网赞赏区](https://akinal5765-byte.github.io/Silverphase/#support)

<a href="docs/site/support/coffee.png"><img src="docs/site/support/coffee.png" width="640" height="400" alt="Silverphase 赞赏二维码：微信支付、支付宝。点开查看原图。"></a>
