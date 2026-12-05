import Foundation
import OSLog

enum MobileFailure: LocalizedError {
    case message(String)
    private static let engineLogger = Logger(subsystem: "com.silverphase.editor", category: "RenderEngine")

    static func logEngineDetail(_ detail: String) {
        guard !detail.isEmpty else { return }
        engineLogger.error("Render engine detail: \(detail, privacy: .private)")
    }

    static func engine(_ detail: String) -> Self {
        logEngineDetail(detail)
        if detail.localizedCaseInsensitiveContains("out of GPU memory") {
            return .message(TDetached("There isn’t enough memory to finish processing this photo. Try a smaller output size.",
                "内存不足，无法处理完这张照片。请尝试较小的输出尺寸。",
                "記憶體不足，無法處理完這張照片。請試試較小的輸出尺寸。"))
        }
        return .message(TDetached("This photo couldn’t be processed. Try opening it again.",
            "无法处理这张照片。请重新打开后再试。",
            "無法處理這張照片。請重新開啟後再試。"))
    }
    var errorDescription: String? { if case .message(let s) = self { return s }; return nil }
}
