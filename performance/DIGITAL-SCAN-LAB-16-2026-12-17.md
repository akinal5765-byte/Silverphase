# Silverphase Lab 16 数字冲扫试验记录

2026-12-17 · 基线为 [#106](https://github.com/akinal5765-byte/Silverphase/pull/106) 的 `8f3601a` · macOS 独立测试版 · 共享 C++20 / Metal

## 看图时先判断什么

从 Portra 400、匹配原图、100% 强度和默认扫描参数开始。将同一幅画面的 0%、Lab 15、Lab 16 和 Supra Endura 印放一起看。先看脸颊、嘴唇和发丝，再沿白纱、气球、云层往最亮处看。最后看黄色车身、灯箱和花瓣，确认它们在高亮度下仍有辨识度。建议再试 Gold 200 和 Ektar 100。50% 用来判断混合是否顺畅。

**本次取舍**　以显影后已知的三层密度生成正像，把明度、颜色和显示端的高光处理分开。保留情绪和光源色，弱化亮部接近中性色时的染色。代价是部分暖黄、金属反光和淡彩会变淡。Lab 15 已经留有较长的中性高光过渡，Lab 16 的主要收益在色彩。未改材料表、拍摄、显影或相纸模型，未增加用户控件。

## 真实扫描与模拟负片的边界

一个简化的透射扫描模型可以写成

```text
I_j = dark_j + ∫ L(λ) S_j(λ) 10^[-D_base(λ) - Σ_k d_k a_k(λ)] dλ
D_j = -log10((I_j - dark_j) / (I_blank,j - dark_j))
```

这里 L 是光源，S 是读出通道的总光谱响应，d 是显影后的染料量，a 表示单位染料的光谱密度。模型省略了杂散光、噪声、饱和与空间串扰。真实输入需要先做暗电平、光场、线性和曝光校正，再用同卷已冲洗的未曝光片边估计片基与灰雾。片边归一化可消去固定底色的主要影响。宽带积分后取对数依然混有多种染料的响应。[彩色掩蔽](https://patents.google.com/patent/US4306015A/en)还会随影像密度而变化。只减一个橙色常量无法恢复各层曝光。重叠的通道响应需要结合片种、设备和阶梯曝光样本校准。参见 [darktable negadoctor 的片基与动态范围流程](https://docs.darktable.org/usermanual/development/en/module-reference/processing-modules/negadoctor/) 和 [Kodak H-387 印片密度说明](https://www.kodak.com/content/products-brochures/Film/Users-Guide-and-Digital-Recorder-Calibration-and-Aims-H-387.pdf)。

Silverphase 在形成光谱透射率之前就有各层归一化的显影密度。这里直接读出，可避免先模拟扫描光源和染料吸收、再从三个宽带积分结果反解三层的额外误差。该方法只适用于已知内部状态的虚拟负片。真实负片翻拍文件或扫描仪原始文件需要独立输入标定。跳过读出光谱也意味着，来自特定染料光谱与扫描灯组合的色彩不会自动保留。当前保留的是感色、特性曲线、层间作用、曝光和显影等造成的差异。

### 参考实现带来的判断

- [SpektraFilm 原始扫描阶段](https://github.com/andreavolpato/spektrafilm/blob/main/src/spektrafilm/runtime/stages/scanning.py)把胶片或相纸的透射／反射响应转换到观察色空间。直接看负片与用负片形成自然正像是两个任务。
- [SpektraLab 的数字中间片](https://github.com/JamesQiu2005/SpektraLab/blob/main/engine/src/core/digital_intermediate.cpp)提供印片密度、中性阶梯与矩阵校准的参考。这里保留了均匀色块通过同一显影模型的做法。Cineon 的用途、印片目标和数值边界继续单独维护。
- [Negs 的 GPU 对照](https://github.com/noahhaasis/negs/blob/main/docs/gpu-vs-cpu-quality.md)将反转片直扫、印放和实现一致性分开验证。[SpektraCam 的配方](https://github.com/HLyu3/SpektraCam/blob/main/ios/SpektraLab/Model/PhotoRecipe.swift)及其[架构](https://github.com/HLyu3/SpektraCam/blob/main/ARCHITECTURE.md)也提示要区分正片路径和显示端职责。本轮只改虚拟负片的数字正像。
- [Hasselblad FlexColor 手册](https://cdn.hasselblad.com/0b68568e-5c54-4989-a1b6-a38f46177406_flexcolor-manual-scanners.pdf#page=119)中的 3F 工作流说明读出与随后解释可以分开。[Safelight Berlin 的同店比较](https://safelightberlin.com/de/blogs/news/noritsu-vs-fuji-frontier-how-we-scan-film-at-safelight-berlin)值得看成整套工作流的案例。没有同一条底片、同一目标密度、相同白平衡和校色记录，无法把颜色按比例归给胶片、机器与操作员。下一轮应收集同条底片的线性读出、默认出图和人工校色稿，再决定是否值得做设备模拟。本版不标称 Frontier、Noritsu 或 Flextight 复刻。

## 实现与备选

1. 每种胶片在标准显影、标准层间抑制和无拍摄滤镜的情况下，以 0.05 EV 的步长生成 −14 至 +14 EV 的 561 组灰阶。按三层平均密度建立单调索引，跳过平台和回折，重采样成 2049 组中性 CMY 与正像灰度。灰度扣除趾部底值，锚定 18.4% 中灰，以共同名义斜率 0.585 保留片种的反差和肩趾差别。单层接近饱和时不对它强行求逆。
2. 以负片与同密度中性轴的偏差构造两维对数色差。用 36 个非灰线性 RGB 比例各取 −1.5、0、+1.5 EV，拟合朝单位矩阵正则化、每行和为 1 的校正矩阵。色差名义斜率 0.61。黑白片单独去除彩差。拟合不随当前照片或用户的显影反差、滤镜重新追色，避免抵消用户意图。以上系数是本轮观察选择的显示参数，未写入胶片材料。
3. 在固定线性 sRGB 基准中同时考虑亮度和最大通道。高亮压缩时为鲜艳颜色留出空间，弱色反光渐近白色，最后沿等亮度向中性压缩色度并转到输出原色。预览和导出都走同一浮点 Metal 核。当前按 SDR 和 sRGB 边界设计，在 ProPhoto 容器中也会限制高饱和广色域。后续应在 P3 下比较对黄色与蓝紫色的损失。
4. 保留现有两个阶段的控制。基础影调、白平衡与曝光在拍摄侧，扫描侧只控制正像的显示。工艺切换允许「匹配原图」重新拟合，单纯改变强度保留该工艺下的匹配值。数字冲扫的 0% 侧不叠加胶片颗粒、光晕或匹配增益，保留用户主动设置的基础调整、构图和独立外观。恢复强度会恢复胶片设置。未修改光学路线的混合约定。

对比过三种读出方案。第一版采用线性校色和亮度压缩，亮灯箱容易褪色。第二版改用对数色差并加强峰值保护，Portra 粉色与 Ektar 蓝色的极亮区出现局部亮度回落。第三版在压缩时按色度逐渐释放部分峰值余量，修复了测试序列中的回落。它没有恢复已在原始输入或负片肩部丢失的信息。

## 实验结果

采用本地哈希校验的临时副本，在 macOS 编辑器中用 Portra 400 跑八张 RAW。关闭颗粒和相纸眩光，保留默认光晕，启用匹配原图。光学印放和数字冲扫各自测光。逆光人像的光学读数为 +1.21875 EV，Lab 16 数字为 +0.9375 EV。最初用两条工艺读数相同作断言，八张各有两次误报，已改成验证同工艺强度变化的稳定性。跨工艺看图包含测光的影响。下表使用固定曝光单独检查读出，避免混淆两者。

| Portra 400，中性灰，sRGB 8 位取整 | +3 EV | +4 EV | +5 EV |
| --- | --- | --- | --- |
| Supra Endura，关闭高光层次展开，使用合并资源 | 217/217/214 | 219/219/218 | 219/219/218 |
| Lab 15 数字 | 221 | 232 | 239 |
| Lab 16 数字 | 220 | 231 | 239 |

这组印放结果只代表所选相纸和开关。Lab 16 并未相对 Lab 15 多记录几档。对线性比例为 0.95/1/1.05 的偏冷白色，+5 EV 的读数由 225/232/240 变成 237/238/240。这是有意收敛色度，会减弱真实的浅色光源。三组暖色块在 −1 至 +2 EV 的 Oklab 平均有符号色相偏差从 +3.2°、+4.0°、+3.2° 变到 +0.5°、−0.8°、+2.5°。参照是合成线性 sRGB 输入，不能充当肤色真值。

实拍里白纱、气球反光和部分脸部暖色比旧版克制，荷花粉色与红色分离更自然。逆光白裙仍略粉，灯箱顶部可能偏鲑红，天空有轻微紫感，金黄变柔。八张只有一张真实近景人像，还需多肤色、不同光源、阴影人脸与夜间混合光。未把私人照片、哈希清单或导出文件写入仓库。

## 验证与限制

- `engine/tests/digital_scan.py` 在基础资源与 Lab 16 应用包合并资源上均通过。Portra 400、Gold 200、Pro 400H、Ektar 100、Vision3 500T 各测 11 条颜色阶梯，−4 至 +6 EV、每档 4 步，共 2255 点，线性亮度严格递增。另测 40 款元数据标记为拍摄负片的材料，ProPhoto 编码灰阶通道差最大约 0.26 个 8 位色阶。Ilford FP4 Plus Fotufilm 出现灰阶平台，尚未对该片种优化。
- 数字冲扫不依赖所选相纸，改变放大机曝光与滤色不改变输出。拍摄滤镜、显影反差和层间作用仍有效。测试覆盖同分辨率的 live、preview、full、整图与分条、匹配曝光及混合端点。实图预览与全分辨率导出含不同采样，不能要求像素完全一致。
- 两个应用包中引擎资源只有 Metal 库不同。用相应的 dylib 配对各自的包内资源，在同一随机线性输入上比较 Portra 400 和 Gold 200 印放、Cineon 蓝色补偿开与关、底片直扫，五项最大差均为零。八张 RAW 的光学预览 PNG 也逐一相同。最初混用源码目录与应用包，印放有差异，已确认两者的中性印放滤镜数据不同，报告采用应用包结果。
- 6336 × 9504 人像的 100%、50% 与 0% TIFF 完成。100% 的 TIFF 与预览各自转为长边 1080 的 sRGB 图，平均通道绝对差约 0.64 个 8 位色阶。0% 的测试另选中颗粒、光晕和 +1 EV 扫描曝光，与解码显示基准在长边 256 的 Display P3 采样中平均通道绝对差为 0.207 个 8 位色阶。选中的配方值仍保留。校验的 11 份外部原件哈希未变。
- 早期连续处理时 Core Image 报过 Metal `Impacting Interactivity`，后来单独重跑列车、叶片和人像未再报错。另有一次导出后的零强度预览转存图局部错位。独立按 0、100、0、100、0 反复切换并穿插 TIFF 导出，三次读取的 720 × 1080 画布相对首次均无差值大于 500/65535 的通道，未能复现。成因未定，需在持续导出和高内存压力下继续观察。对照页使用独立验证的预览。
- GPU smoke、精确数学守卫、累加器、basic_tone、film_colour、product_blackwhite、camera_filters、paper_grades、overscan_checks、overscan_striped、strip_executor、band_purity 通过。两个工程生成检查、资源检查、macOS Release、iOS 模拟器 Release 通过。桌面 Debug 全套 622 项，0 失败、53 跳过，涉及旧照片缺失、外部验证开关和基准测试。另启真实清单跑两项数字冲扫与 42 项参数测试，44 项通过。未验证 iOS 真机、系统相册、整套交互或持续大图内存峰值。
- 校准表约 32 KiB，数字读出从光谱积分、逐通道曲线和输出三个步骤合并为单次 Metal 调度，减少两张中间 RGB 平面的需求。未据此推算整机内存降幅。M1 Pro 16 GB，测试前后热状态均为 nominal，起始负载 22.70 / 12.37 / 9.17，另有前台渲染活动。1800 × 1200 随机线性 ProPhoto RGB、Portra 400、无颗粒光晕眩光、已缓存负片，交替更改扫描曝光并交换两版执行顺序。去掉前两轮后各 12 次，引擎 reprint 耗时中位数分别为 8.70 和 4.45 ms。单次波动明显，仅作方向性参考，不代表整张 RAW 的导出速度。

## 本机复验

在有 Metal Toolchain 的 Xcode 27.1 下执行，独立衍生数据目录可自行指定。真实照片按 [macOS 验证指南](../modern_UI/Spektrafilm/VALIDATION.md) 提供外部清单和副本。此处不含用户路径与照片。

```sh
export DEVELOPER_DIR=/Applications/Xcode-27.1.app/Contents/Developer
export SILVERPHASE_LOCAL_MATERIALS=0
engine/build.sh all
engine/build.sh dylib
SPEKTRAFILM_ENGINE_RESOURCES="$PWD/modern_UI/Spektrafilm/Spektrafilm/Resources/engine" \
  python3.10 engine/tests/digital_scan.py
xcodebuild -project modern_UI/Spektrafilm/Spektrafilm.xcodeproj \
  -scheme Spektrafilm -configuration Release -derivedDataPath build/ScanLab16 \
  'PRODUCT_NAME=Silverphase Lab 16' PRODUCT_MODULE_NAME=Silverphase \
  PRODUCT_BUNDLE_IDENTIFIER=com.silverphase.editor.lab16 \
  'OTHER_SWIFT_FLAGS=$(inherited) -DSILVERPHASE_DIGITAL_SCAN_LAB' build
```

首轮验收以独立应用为准。先判断肤色与有色高光的代价，再用同条负片的真实扫描对照确定校色强度。若高饱和 P3 内容或不同肤色出现系统性误差，优先检查读出矩阵、色域边界和肩部过渡，不向胶片材料写入显示补偿。
