# 框外取景：开发机实验 / Outside-frame field test

**简体中文**　[English](#english)

本实验只在 Debug 的图库「设置 → 诊断 → 框外取景实验」里。点「开始验证」才请求相机。退出后使用原有拍摄页。不是发版功能，不改 Duo、锁屏相机、胶片预览、相册、常规拍摄会话或保存流程。

## 先证实双路画面，再验证拍照规格

1. 「开始验证」是**纯预览**：发现系统公布的物理广角＋超广角组合，选择设备真实支持的 MultiCam 格式与帧率，连接两个独立视频输出，不加入照片输出。显示权限、配置、启动阶段、具体预算/失败原因、两路实际帧计数；主摄、超广角未拼接时分别显示。收到两路实际画面才算双摄流证明。未收到画面时不会永远等待。
2. 只有工厂外参、实际帧内参、原生未镜像/未防抖方向、超广角畸变校正、时间差和投影覆盖检查通过，才展示主摄居中、超广角暗部的合成图。未通过时仍显示独立的两路真实画面及原因，不伪造拼接。远景对齐不等于近物没有视差。
3. 「验证拍照规格」是独立可选的第二阶段。释放纯预览会话，再测主摄的 `.photo` 单摄基线并建立双摄图；只允许保留最高即时照片尺寸、RAW/编码/闪光集合、主摄采样与近似视场以及 `.quality` 配置。验证失败不允许拍照，不降低普通拍摄画质。「验证快门」只从主摄拍一张，显示实际格式与尺寸，不保存。规格相同不等于画质、快门或耗电相同。
4. 预算超限、系统压力、中断、缺帧、低电量或内存警告时停止并释放图。配置和帧等待均有超时诊断；不自动重启，不改变普通相机图。帧率 override 在加入输入后设置（系统会在加入输入时清除旧值）。

**上机验收**：在普通 iPhone 先以「开始验证」得到两个独立物理镜头都在持续送帧的证据，记录两个计数、实际尺寸/帧率、硬件/压力成本、标定结果。再试第二阶段并比较同场景普通相机的实际 RAW 类型、像素尺寸、暗光噪声、快门延迟，不能把纯预览成功当成可拍照。分别观察远景、近手指、旋转、背景再返回、来电/相机中断、低电量与热压力；退出后用常规相机切镜头、连拍、确认原片和显影。设备拒绝时记录具体屏上原因。非 Debug、前摄、裁切、多焦段、色差匹配、近物深度拼接、生产拍摄/保存未实现。使用 2.35:1 等裁切时还可另行利用同一主摄尚未裁掉的像素，不当作超广角双摄证据。

## English

Debug only: **Library → Settings → Diagnostics → Outside-frame camera lab**. Start explicitly; exit to use the ordinary capture UI. Release, Duo layout, locked camera, film processing and saves are unchanged.

**Two stages, with separate acceptance criteria.**

- Start runs a video-only MultiCam graph with distinct physical wide and ultra-wide inputs, distinct video outputs, no photo output. It reports progress, actual format, frame counters, costs and explicit failures. The two independent live views are shown until both factory and per-frame calibration, unmirrored unstabilized orientation, ultra-wide distortion correction, timestamp proximity and coverage checks permit a real dim-exterior composite. Missing calibration no longer prevents proving that two real video streams exist.
- Only after both physical feeds arrive, the optional photo-capability stage stops the first graph. It measures the normal `.photo` baseline and requires the separate `.inputPriority` MultiCam graph to preserve immediate still dimensions, RAW/codec/flash capabilities, approximate main FOV and binning, and the `.quality` prioritization. A refusal never substitutes reduced quality; it leaves ordinary capture unchanged. Only the verified main output is connected to a still. The verification shutter reports a real still's resolved format and dimensions without retaining it. Equal settings do not establish equal optical quality, latency or runtime cost.
- The documented input frame-duration override is set after adding the input, because AVFoundation resets it on add. Both input formats and frame rates are negotiated from actual advertised support. Stop on excessive budgets, pressure, interruption, missing frames, low power and memory warnings. A UI startup watchdog is independent of the potentially blocking AVFoundation queue. Separate frame-counter progress prevents one live stream from satisfying a dual-stream stall check.

On a real phone record both real counters, formats, frame rate, budget and alignment separately from photo-capability results. Compare actual RAW type, resolved pixel size, noise and shutter lag to normal capture. Check near/far seams, rotation, backgrounding, interruption, power and pressure. Afterwards exit and verify normal lens changes, successive shots, original + developed save. No mode or resolution should silently degrade. Film, multiple primary focal lengths and production shutter integration are not part of this lab. Same-sensor extra pixels under a cropped output ratio are a separate option, not evidence of a second sensor.

**Sources / 依据:** [Apple MultiCam API](https://developer.apple.com/documentation/avfoundation/avcapturemulticamsession), [device sets](https://developer.apple.com/documentation/avfoundation/avcapturedevice/discoverysession/supportedmulticamdevicesets), [AVFoundation MultiCam session and costs](https://developer.apple.com/videos/play/wwdc2019/249/), and matching SDK headers for AVCaptureInput, AVCaptureSession, AVCaptureDevice and AVCapturePhotoOutput.
