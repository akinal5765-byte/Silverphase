//  Library.swift — a sequence can contain files from several locations.
//  A folder contributes its immediate photos in natural filename order.

import AppKit
import UniformTypeIdentifiers

enum Library {
    static func frames(at url: URL) -> [Frame] {
        var isDir: ObjCBool = false
        guard url.isFileURL,
              FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return [] }
        if !isDir.boolValue {
            return ImageDecoder.openable.contains(url.pathExtension.lowercased()) ? [Frame(id: url)] : []
        }
        let items = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])) ?? []
        return items
            .filter {
                ImageDecoder.openable.contains($0.pathExtension.lowercased()) &&
                (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == false
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .map { Frame(id: $0) }
    }

    @MainActor
    static func chooseFilesOrFolder() -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = T("Choose a folder of photos or select one or more image files.", "打开存有照片的文件夹，或选择一个或多个图像文件。", "開啟存放照片的資料夾，或選擇一或多個影像檔案。")
        panel.allowedContentTypes = [.folder, .image, .rawImage, .tiff, .png, .jpeg, .heic, UTType(filenameExtension: HalfFramePair.fileExtension) ?? .json]
        return panel.runModal() == .OK ? panel.urls : []
    }

    /// Match aliases to the same path without changing any existing Frame.id
    /// (and thereby its sidecar/cache identity). Distinct files with the same
    /// name in different folders remain distinct.
    private static func key(for url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
    }

    /// Expand files/folders in input order. Old sequence members keep their
    /// position; within a dropped folder its normal natural order is retained.
    static func frames(from urls: [URL], excluding existing: [Frame] = []) -> [Frame] {
        var seen = Set(existing.map { key(for: $0.id) })
        var out: [Frame] = []
        for u in urls {
            for f in frames(at: u) where seen.insert(key(for: f.id)).inserted {
                out.append(f)
            }
        }
        return out
    }

    /// Finder providers can supply either an NSURL or URL-representation data.
    /// Resolve in provider order rather than the order asynchronous loads end.
    @MainActor
    static func droppedFileURLs(from providers: [NSItemProvider]) async -> [URL] {
        var urls: [URL] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            guard let item = try? await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) else { continue }
            let url = (item as? URL) ?? (item as? Data).flatMap {
                URL(dataRepresentation: $0, relativeTo: nil)
            }
            if let url, url.isFileURL { urls.append(url) }
        }
        return urls
    }
}
