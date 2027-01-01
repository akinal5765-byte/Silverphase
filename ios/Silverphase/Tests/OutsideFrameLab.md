# 框外取景：开发机实验 / Outside-frame field test

**简体中文**　[English](#english)

本实验只在 Debug 的图库「设置 → 诊断 → 框外取景实验」里。点「开始验证」才请求相机。退出后使用原有拍摄页。不是发版功能，不改 Duo、锁屏相机、胶片预览、相册、常规拍摄会话或保存流程。

- 用真 1× 主摄填中央；超广角只填暗色框外。仅测试后置物理镜头，不切换镜头、不画模拟素材。帧经同步与标定（内参及工厂旋转）投影，无法覆盖或对齐就不显示。远景对齐不等于近物无视差；没有深度时不尝试伪造接缝。
- 先测主摄的 `.photo` 基线，再单独建立双摄会话。后者只能用 `.inputPriority`；显式连接主摄至照片输出，两个物理镜头各自连接视频输出。只试保留最高即时照片尺寸、RAW/编码/闪光集合、主摄采样与视场近似相同的 4:3 模式，不缩小照片来换可用性。辅助镜头取受支持的小尺寸（最长边不大于 1280）与 12 fps，界面最多约 10 fps。预算超限、标定丢失、系统压力或中断时停止；不会强制切换到低画质。退出后可回普通相机。
- 「验证快门」只从主摄拍一张，显示实际格式与尺寸，不写入磁盘、相册或图库。**规格相同不等于画质、快门或耗电相同。** 最终成片没有使用辅助摄像头；该实验也未接入胶片显影。
- 使用 2.35:1 等裁切时，还有不增加镜头的方案：从主摄原始取景帧显示导出框外尚未裁掉的部分。这不可能再现 1× 满幅以外的视野，不作为双摄实验的替身。

**上机验收**：在普通 iPhone 比较同场景单摄和实验的实际 RAW 类型与像素尺寸、暗光噪声、快门延迟。分别观察远景、近手指、旋转、背景再返回、来电/相机中断、低电量与热压力；退出后用常规相机切镜头、连拍、确认原片和显影。设备若拒绝，记录屏上的原因而非降低规格。非 Debug、Duo、前摄、裁切、多焦段、色差匹配、近物深度拼接、生产拍摄/保存未在此实验实现。

## English

Debug only: **Library → Settings → Diagnostics → Outside-frame camera lab**. Start explicitly; exit to use the ordinary capture UI. Release, Duo layout, locked camera, film processing and saves are unchanged.

In this experiment the rear 1× wide camera supplies the centre and the **only** still output. A real synchronized physical ultra-wide stream supplies the dim exterior, using per-frame intrinsic matrices and factory extrinsic rotation (infinity-plane projection, not depth-aware stitching). Missing calibration, insufficient coverage and unsuitable graph capabilities fail closed. A narrower output crop can separately reveal extra pixels from the same sensor; it cannot see beyond the full 1× view.

A temporary .photo single-camera baseline is compared to a separate .inputPriority MultiCam graph. Match immediate photo dimensions and available RAW/codec/flash sets, main binning and approximate field of view. Small 4:3 ultra-wide input at 12 fps, preview at most ~10 fps. Stop on excessive cost, pressure, interruption or missing synchronized frames. “验证快门” tests one real primary still and reports format/resolved dimensions **without retaining it**. Equal advertised settings do not establish equal image quality, latency or runtime cost.

On a real phone compare RAW type, resolved pixel size, noise and shutter lag against normal capture. Check near/far seams, rotation, backgrounding, interruption, power and pressure. Afterwards exit and verify normal lens changes, successive shots, original + developed save. No mode or resolution should silently degrade. Film, multiple primary focal lengths and production shutter integration are not part of this lab.

**Sources / 依据:** [Apple MultiCam API](https://developer.apple.com/documentation/avfoundation/avcapturemulticamsession), [device sets](https://developer.apple.com/documentation/avfoundation/avcapturedevice/discoverysession/supportedmulticamdevicesets), [AVFoundation MultiCam session and costs](https://developer.apple.com/videos/play/wwdc2019/249/), and the matching SDK headers for AVCaptureSession, AVCaptureDevice and AVCapturePhotoOutput.
