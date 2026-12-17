# 数字冲扫研究：用已知负片标定数字正像

2026-12-17 · 比较基线 [Lab 16](DIGITAL-SCAN-LAB-16-2026-12-17.md)（[#106](https://github.com/akinal5765-byte/Silverphase/pull/106)，`bddf623`）。**只在单独编译的研究版生效。** 未修改普通版配方、用户界面、胶片数据、拍摄、显影或印放，也不涉及预览内存优化。

## 先看普通曝光，再看压力样本

用下方命令生成两张 Portra 400 对照。每行从左到右：sRGB 来源、Supra Endura 印放加高光层次展开、Lab 16 数字冲扫、研究版数字冲扫。左列始终是原图；右三列关闭自动曝光、颗粒、光晕、眩光和扫描锐化，分别在拍摄端加 0 或 1.5 EV。显示图是 8 位 sRGB，数值测试另用线性输出。

- **0 EV**：我更喜欢研究版对橙色航天服和傍晚天空的处理。相对 Lab 16，橙色少偏红，天色少偏紫。相比印放，塔架和猫眼附近的暗部更松，灯光与天空的反差也更小。想要有力的明暗对比，印放仍然有优势。
- **+1.5 EV**：看脸颊、衣袖、咖啡杯反光和碟子。研究版抑制了部分红偏，但橙色衣料仍偏粉，杯中暖黄也容易变浅。不能据此宣布肤色或高光已经通过验收。

这四张是已成像的公开照片，不是场景线性 RAW，更不是同底片实扫。它们能看出两条路线的取舍，证明不了哪一条更真实。要决定是否值得作为第二条路线，还需要在不同肤色、混合光及高饱和宽色域的正常曝光照片上，固定片种、曝光、白平衡和强度做盲选。若数字冲扫只在印放丢高光时受欢迎，就还不是独立的成像理由。

## 研究依据和取舍

**负片。** [Kodak Portra 400 技术资料](https://business.kodakmoments.com/sites/default/files/files/products/portra400-techpub-e4050.pdf#page=5)分别列出特性曲线与染料光谱密度。[Trichroma Lab](https://trichromalab.com/film/kodak-portra-400)的 665、525、455 nm 片边读数取决于测量条件，不能当作所有扫描仪通用的固定橙色。Silverphase 已有显影后的三层相对密度，因此沿用 Lab 16 的直接读出。没有先假设扫描灯、染料吸收和传感器再反解；也不能用本实验反转外部扫描底片。

**工艺。** [FlexColor 手册的 3F 工作流](https://cdn.hasselblad.com/0b68568e-5c54-4989-a1b6-a38f46177406_flexcolor-manual-scanners.pdf#page=10)把采集与成像解释分开。[NordicLab 同一张底片的比较](https://nordiclab.org/projects/optiscan-135-scan-comparison/)中，Frontier 和 Noritsu 两份结果的中间调 L* 分别为 57 和 35，平均彩度分别为 19.5 和 15.0。结合 [Safelight 的实际工作流](https://safelightberlin.com/de/blogs/news/noritsu-vs-fuji-frontier-how-we-scan-film-at-safelight-berlin)，这些差异不应全部归因于机器。本实验不模仿厂牌，黑场沿用片种灰阶的底端，曝光和色平衡沿用用户设置，不逐张按分位数拉黑白、猜中性或抹掉暖光。只改变如何分离色彩和向显示白点过渡。

**色彩。** [Finlayson 等人的根多项式研究](https://ueaeprints.uea.ac.uk/id/eprint/52673/)指出，任意 RGB 多项式会随曝光改变颜色。这里用归一化的平方根色度作变量，另保留亮度标尺；不是照搬该论文算法。[Ottosson 的线性 sRGB 与 LMS 矩阵](https://bottosson.github.io/posts/oklab/)用于亮部插值，色相评估则用完整的 Oklab。两者不是一个变换。

## 研究版如何生成一张正像

1. **同片种的虚拟色卡。** 基线先用 561 级灰和 108 个彩色探针建立密度灰阶与分色矩阵。额外在标准显影下，以 24 个色相方向、7 个半径、−2 至 +3 EV 共 1,008 个彩色探针和 6 个同曝光中性点，再走同一套胶片响应。无外部照片、相纸、每幅图的统计量或用户显影偏移参与拟合。
2. **保留胶片，而非反演回原图。** 对每个色块，令 C 为基线分色后的正值倍率，R 为输入 RGB 除以其通道均值，g 和 f 为同曝光中性块、该色块在片种灰阶上的亮度。拟合从 z = √(C / mean(C)) 到 √(R × g / f / mean(C)) 的残差，在正交于灰轴的平面上取一至三阶共 9 项，无常数项。对过饱和样本降低权重，用岭回归抑制病态方向。成像时只取 70% 残差，向量长度软限至 0.35，单通道不低于原 z 的 40%，平方后乘回 mean(C)。这保留了片种的灰阶、曝光响应及部分色彩差异；70% 是试验取舍，不是物理常数。
3. **拟合不可靠时整条旁路。** 公开片种的系数 Frobenius 范数分成约 0.65–1.26 和 3.37–6.08 两组。大于 2 时不应用残差，也不切换亮部曲线。此阈值只在当前公开目录验证过，不是新材料的通用保证。黑白片不拟合彩色项。
4. **高光让色与明度分开。** 红、绿通道在饱和黄里交替成为最大值时，直接用最大通道决定高光过渡曾出现亮度回落。改用 ΣRGB³ / ΣRGB² 与亮度的加权值决定肩部，实际色域边界仍检查三个通道。需要退饱和时，沿平方根 LMS 向 D65 收拢，再恢复选定亮度并柔和限色域；避免在 RGB 里直接混白导致亮橙转粉。扫描曝光、色温、色调、反差、柔和度仍可调。
5. **隔离。** 只有 C++ 和 Metal 都定义 `SILVERPHASE_VIRTUAL_SCAN_STUDY=1` 的组合才用新读出。同一次调度，接受拟合时增加 9 个 float4 和 1 个标志，不加全幅中间图。普通与研究构建使用不同内核名，误配会报错。会增加拟合和逐像素运算，未测交互时延；不是性能 PR。配方不写入试验版本号，要复现研究结果须保留对应构建与材料。

## 检验结果与边界

Apple M1 Pro，Xcode 27.1；两套独立编译的原生引擎，公开材料。对照另有第三套在修改前从 `bddf623` 编译的普通引擎。最终检验网格使用未参与拟合的 113 个方向和 10 个半径，−4 至 +6 EV 每 0.25 EV 一步。共 41 个负片入口，每个 46,330 点，合计 1,899,530 点。这里按入口计数，包含继承 Vision3 500T 的 CineStill 800T，不代表 41 份独立测量。

表内都是相对**合成输入**的 Oklab 最短色相角绝对偏移（度），不是实扫误差，也不代表视觉质量评分。中间调取 [−1, +2] EV，高光取 (+2, +4] EV；分别列出均值、每种片的第 95 百分位和均值。最后一行是 29 个生效入口各项统计的等权平均，不是全体点的 p95。

| 片种 | 中间调均值：基线 → 研究 | 中间调 p95 | 高光均值 |
| --- | ---: | ---: | ---: |
| Portra 400 | 4.15 → 2.28 | 10.71 → 6.52 | 4.46 → 2.26 |
| Gold 200 | 3.66 → 2.12 | 9.11 → 5.79 | 3.07 → 2.93 |
| Pro 400H | 4.04 → 1.88 | 10.07 → 5.13 | 4.12 → 1.72 |
| Ektar 100 | 3.65 → 2.03 | 9.57 → 5.93 | 3.22 → 1.69 |
| Vision3 500T | 4.26 → 1.77 | 11.07 → 4.54 | 4.61 → 2.03 |
| 29 个入口 | 3.87 → 2.13 | 10.12 → 6.04 | 3.96 → 2.23 |

- 在 29 个生效入口，整个 EV 区间的相邻亮度回落从 130 处降到 0，最小线性亮度增量从 −0.011739 变为 +0.000932。9 个黑白和 Phoenix、Metropolis、Turquoise 三个特殊入口的色块读数完全不变。**Metropolis 原有的 1,149 处亮度回落仍在**；这里优先保留其原始表现。不能推广为所有场景或所有片种均单调。
- 普通构建与独立基线的所有色块中心读数完全相同，普通 Metal 库 SHA-256 相同。另用随机图核对印放及高光展开、底片直扫、Cineon（蓝色补偿开关）、反转片直扫和零强度，三套输出逐像素相同。这不构成对所有照片或导出封装的穷举证明。
- 研究版通过相纸独立、灰阶、11 条颜色阶梯、ProPhoto 三档同尺寸输出、整图和分条、拍摄滤镜、显影、混合、五项扫描控制往返及负片缓存、两种错误配对检查。签名与资源核对通过，包内引擎资源和普通版仅 Metal 库不同。未安装或启动应用，未跑真机、私人 RAW 或实体底片对照。

## 复验

在 Apple silicon Mac 上使用带 Metal Toolchain 的 Xcode，普通版和独立基线需用相同工具链、同一公开材料。先在**未改动的基线副本**执行 `engine/build.sh dylib`；将其 `engine/build/libspektrafilm_engine.dylib` 与整个 `engine/resources/` 复制到一个新目录并列存放。下面的 BASE 指向该目录；不传 `--baseline` 只能比较当前普通构建与研究构建。

```sh
export DEVELOPER_DIR=/Applications/Xcode-27.1.app/Contents/Developer
export SILVERPHASE_LOCAL_MATERIALS=0
engine/build.sh dylib
engine/build.sh virtual-scan
python3.10 engine/tests/virtual_scan.py --baseline "$BASE"
cmp "$BASE/resources/spektrafilm.metallib" engine/resources/spektrafilm.metallib
```

数值测试只需 NumPy。加 `--proofs /path/to/new-directory` 生成开头两张对照，不覆盖已有目录；另需 Pillow 和本机自带这四张照片的 [scikit-image](https://scikit-image.org/docs/stable/api/skimage.data.html)（本次 0.19.2）。来源依次为 NASA 的 Eileen Collins 肖像（公有领域）、Rachel Michetti 摄于 Pikolo Espresso Bar 的咖啡杯（CC0）、Stefan van der Walt 的 Chelsea（CC0）、SpaceX 的 DSCOVR 发射照片（公有领域）。不联网下载，不访问私人相册，不把照片或输出写进 Git。

需要对照版界面时，在独立工作副本执行：

```sh
SILVERPHASE_LOCAL_MATERIALS=0 engine/build.sh bundle
tools/build-virtual-scan-study.sh
```

脚本在 `build/VirtualScanStudy` 生成本地签名的 **Silverphase Scan Study**，使用独立的 bundle ID、设置和缓存路径。只替换该试验包内的 Metal 库。不安装、不启动、不用于发布。使用照片副本，选「数字冲扫」查看试验；「印放」保留作为对照。
