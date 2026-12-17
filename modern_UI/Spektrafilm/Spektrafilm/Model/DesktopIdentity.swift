import Foundation

/// Product-owned desktop runtime namespaces. The former SpektraLab
/// directories may also belong to an upstream installation; no default
/// cache/cleanup or settings operation may write into those directories.
enum DesktopIdentity {
    #if SILVERPHASE_DIGITAL_SCAN_LAB
    // The test build must never update production sidecars or picked recipes.
    static let bundleIdentifier = Bundle.main.bundleIdentifier ?? "com.silverphase.editor.scanlab"
    private static let directory = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Silverphase Scan Lab"
    #else
    static let bundleIdentifier = "com.silverphase.editor"
    private static let directory = "Silverphase"
    #endif
    static let supportDirectory = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appending(path: directory, directoryHint: .isDirectory)
    static let logsDirectory = FileManager.default
        .urls(for: .libraryDirectory, in: .userDomainMask)[0]
        .appending(path: "Logs/" + directory, directoryHint: .isDirectory)
    static let cacheDirectory = FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appending(path: bundleIdentifier, directoryHint: .isDirectory)
}
