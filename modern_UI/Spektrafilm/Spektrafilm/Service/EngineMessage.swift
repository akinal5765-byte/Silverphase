//  EngineMessage.swift — an engine failure, said to the person who is looking
//  at it.
//
//  `spk_last_error` is written for whoever is changing the engine, and it
//  should be: "run engine/build.sh bundle" is the fastest possible answer for
//  a developer and completely useless to a photographer, who has no checkout,
//  no build script and nothing to do with either. That was the last item on
//  HANDOFF-DISTRIBUTION §2.6, and it is a shipping problem rather than a
//  cosmetic one — a message a user cannot act on turns a fixable install into
//  an app that "just doesn't work".
//
//  Two rules here, and the second is the one that keeps this honest:
//
//  1. **Only the classes that actually reach a user are rewritten.** A
//     mistranslated error is worse than a technical one, so anything not
//     recognised is passed through rather than replaced with a shrug.
//  2. **The technical text is never destroyed.** `technical(_:)` is what a
//     log line and a bug report carry, and the rewritten message keeps the
//     original in parentheses wherever it might narrow the problem down.
//     Hiding it would trade one unusable report for another.

import Foundation

enum EngineMessage {

    /// What kind of failure this is, as far as the app can tell.
    ///
    /// It exists so that the *user-facing* sentence and the *log record* cannot
    /// drift: both are chosen from one classification rather than each deciding
    /// for itself what "too large" looks like. RFC-016 §11.5 is the other
    /// reader — a refusal is a visible event, and this is what says it is one.
    enum Kind: String, Sendable {
        case cancelled
        /// An incomplete install: the resources or the metallib are missing.
        case install
        /// The engine's fast-math guard, which refuses to start rather than
        /// render slightly wrong.
        case fastMath = "fast_math"
        /// No Metal device, or one the engine could not use.
        case metal
        /// The frame is past a limit: more pixels than the engine's cap, or a
        /// long edge the GPU cannot make a texture of.
        case size
        /// A print stock with no baked preview LUT.
        case printLUT = "print_lut"
        /// Out of memory, most likely at the full tier.
        case memory
        /// Not recognised; the raw text is passed through.
        case unknown

        /// A **refusal**: the app declined to render this frame, and the user
        /// is owed the reason (§11.5). A cancellation and a missing install are
        /// not refusals — one is not a failure and the other is not about the
        /// frame — and neither gets a badge.
        var isRefusal: Bool {
            switch self {
            case .size, .memory, .metal: true
            case .cancelled, .install, .fastMath, .printLUT, .unknown: false
            }
        }

        /// The canvas badge for a refusal, or nil when there is nothing to
        /// refuse. Short: it shares a corner with "full resolution…".
        var badge: String? {
            switch self {
            case .size, .metal: TDetached("refused · too large", "无法渲染 · 图像过大", "無法算圖 · 影像過大")
            case .memory: TDetached("refused · out of memory", "无法渲染 · 内存不足", "無法算圖 · 記憶體不足")
            default: nil
            }
        }
    }

    /// The engine's own words, unabridged. For a log, a bug report, and the
    /// canvas trace — never the only thing a user is shown.
    static func technical(_ error: Error) -> String { "\(error)" }

    static func kind(_ error: Error) -> Kind {
        if let failure = error as? ImageDecoder.Failure, case .noFrameBuffer = failure { return .memory }
        let lower = "\(error)".lowercased()
        // A cancelled render is not a failure and must not read like one.
        if lower.contains("cancelled") { return .cancelled }
        if lower.contains("resources are missing") || lower.contains("build.sh")
            || lower.contains("bake_resources") || lower.contains("metallib") { return .install }
        if lower.contains("fast math") { return .fastMath }
        if lower.contains("no metal") || lower.contains("mtldevice")
            || lower.contains("metal device") { return .metal }
        if lower.contains("too large") || lower.contains("max_mp")
            || lower.contains("megapixel") { return .size }
        if lower.contains("print-preview lut") || lower.contains("print_luts.json") { return .printLUT }
        if lower.contains("out of memory") || lower.contains("out of gpu memory")
            || lower.contains("allocation") { return .memory }
        return .unknown
    }

    /// The same failure, for someone who did not build this.
    ///
    /// `@MainActor` because the copy now comes from the language setting
    /// (`Localization.shared.resolved`), which is main-actor state. Both
    /// callers already are — `Session.noteFailure` and `ExportPage` — and the
    /// alternative, reading `Locale.preferredLanguages` here, is what made
    /// this function disagree with the rest of the window once the interface
    /// gained a language picker of its own.
    @MainActor
    static func userFacing(_ error: Error) -> String {
        let raw = "\(error)"
        switch kind(error) {
        case .cancelled:
            return T("The render was cancelled.",
                     "渲染已取消。",
                     "算圖已取消。")

        // An incomplete install. This is the case the handoff named: the
        // engine says "the engine's resources are missing at … ; run
        // engine/build.sh bundle", which is right for a checkout and
        // meaningless for a download.
        case .install:
            return T("This copy of Silverphase is missing part of itself and cannot render. Download it again, or move it out of the disk image into Applications if it is still running from there. (\(raw))",
                     "这份 Silverphase 缺少必要的文件，无法渲染。请重新下载；如果仍在从磁盘映像运行，请将应用移至「应用程序」文件夹。（\(raw)）",
                     "這份 Silverphase 缺少必要的檔案，無法算圖。請重新下載；如果仍是從磁碟映像檔執行，請將 App 移至「應用程式」資料夾。（\(raw)）")

        // The fast-math guard fired. The engine refused to start rather than
        // render inaccurately, which is the right call and needs saying as
        // one — the app is not broken, this build of it is.
        case .fastMath:
            return T("This build of Silverphase was compiled with a maths setting that would render colours slightly wrong, so it refused to start rather than lie to you. Please report the build you downloaded. (\(raw))",
                     "此版本的 Silverphase 使用的编译设置会使渲染色彩略有偏差，因此应用停止启动。请反馈你下载的版本。（\(raw)）",
                     "此版本的 Silverphase 使用的編譯設定會使算圖色彩略有偏差，因此 App 不會啟動。請回報你下載的版本。（\(raw)）")

        case .metal:
            return T("Silverphase needs a Metal-capable GPU and could not find one on this Mac.",
                     "Silverphase 需要支持 Metal 的 GPU，但在这台 Mac 上未找到。",
                     "Silverphase 需要支援 Metal 的 GPU，但在這台 Mac 上找不到。")

        // The frame is bigger than the engine will accept — either more pixels
        // than the cap (a Phase One IQ4 150's 14204 x 10652) or a long edge the
        // GPU cannot make a texture of. Both say so in the raw text, which is
        // the half that tells the user how far over they are.
        case .size:
            return T("This frame is larger than Silverphase can render. The biggest it takes is a 150 MP camera's frame, and a very wide panorama can be refused for the GPU's texture limit even when it is under that. (\(raw))",
                     "此图像超出 Silverphase 的渲染尺寸上限。应用最多支持 150 MP（1.5 亿像素）的图像；即使未超出此上限，超宽全景图也可能因 GPU 的纹理尺寸限制而无法渲染。（\(raw)）",
                     "此影像超出 Silverphase 的算圖尺寸上限。App 最多支援 150 MP（1.5 億像素）的影像；即使未超出此上限，超寬全景也可能因 GPU 的紋理尺寸限制而無法算圖。（\(raw)）")

        // A print stock with no baked preview LUT. The engine's message
        // already lists what is available, which is the useful half; what it
        // does not say is that the *print itself* is unaffected.
        case .printLUT:
            return T("There is no baked preview for that paper, so the fast flip is unavailable for it — printing on it still works normally. (\(raw))",
                     "此相纸没有预计算的预览，无法快速切换，但仍可正常印相。（\(raw)）",
                     "此相紙沒有預先計算的預覽，無法快速切換，但仍可正常印相。（\(raw)）")

        // The same allocation failure can happen on open, render or export.
        case .memory:
            return T("There wasn't enough memory to finish. Close other apps and retry. (\(raw))",
                     "内存不足，未能完成。请关闭其他应用后重试。（\(raw)）",
                     "記憶體不足，未能完成。請關閉其他 App 後再試。（\(raw)）")

        // Not recognised: pass it through. A wrong guess about what a user
        // should do is worse than an unfamiliar sentence.
        case .unknown:
            if raw.lowercased().contains("no profile") {
                let stock = raw.split(separator: "'", omittingEmptySubsequences: false).dropFirst().first.map(String.init) ?? ""
                return T("The saved material profile is unavailable: \(stock). Choose another film or paper in the inspector to develop this photo. The original photo and saved edit have been preserved.",
                         "保存的材料配置不可用：\(stock)。请在工艺面板重新选择胶片或相纸后显影。原始照片和保存的编辑记录未被更改。",
                         "儲存的材料配置無法使用：\(stock)。請在工藝面板重新選擇膠片或相紙後顯影。原始照片與儲存的編輯記錄未被變更。")
            }
            return raw
        }
    }
}
