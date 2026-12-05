#if SILVERPHASE_APP && (DEBUG || SILVERPHASE_SONY_CAMERA_CANDIDATE)
import Foundation

/// Catalogue formats are known at listing time; determining them must never
/// require downloading a thumbnail or original.
enum MobileTetherPhotoFormat: String, CaseIterable, Identifiable {
    case all, raw, jpeg, heif, paired, other
    var id: Self { self }

    static func fromFilename(_ name: String) -> Self {
        switch (name as NSString).pathExtension.lowercased() {
        case "arw", "dng", "nef", "nrw", "raf", "cr2", "cr3", "rw2", "orf", "pef", "srw": .raw
        case "jpeg", "jpg", "jpe": .jpeg
        case "heic", "heif", "hif": .heif
        default: .other
        }
    }

    func matches(_ name: String) -> Bool { self == .all || self == Self.fromFilename(name) }

    var badge: String? {
        switch self {
        case .all, .paired, .other: nil
        case .raw: "RAW"
        case .jpeg: "JPEG"
        case .heif: "HEIF"
        }
    }
}

extension MobileTetherWiFiPhoto {
    var formatBadge: String? {
        let main = MobileTetherPhotoFormat.fromFilename(name).badge
        guard let companion, let main, let other = MobileTetherPhotoFormat.fromFilename(companion.name).badge else { return main }
        return "\(main)+\(other)"
    }

    func matches(_ format: MobileTetherPhotoFormat) -> Bool {
        if format == .paired { return companion != nil }
        return format.matches(name) || (companion.map { format.matches($0.name) } ?? false)
    }
}

enum MobileCameraImportPreference {
    case raw, cameraRendered
}

struct MobileCameraImportTarget {
    let selectionID: UInt64
    let photo: MobileTetherWiFiPhoto
}

struct MobileCameraImportPlan: Identifiable {
    let id = UUID()
    let photos: [MobileTetherWiFiPhoto]

    var requiresChoice: Bool { photos.contains { $0.companion != nil } }

    func targets(_ preference: MobileCameraImportPreference) -> [MobileCameraImportTarget] {
        photos.map { photo in
            guard preference == .cameraRendered, let alternate = photo.companion else {
                return .init(selectionID: photo.id, photo: photo)
            }
            let original = MobileTetherWiFiPhoto(id: alternate.id, name: alternate.name, byteCount: alternate.size,
                capturedAt: photo.capturedAt, cameraDay: photo.cameraDay, cameraRatingRaw: photo.cameraRatingRaw,
                cameraProtectRaw: photo.cameraProtectRaw, pixelWidth: alternate.pixelWidth, pixelHeight: alternate.pixelHeight)
            return .init(selectionID: photo.id, photo: original)
        }
    }
}

struct MobileTetherCatalogueFilter: Equatable {
    var format = MobileTetherPhotoFormat.all
    var day: Date?
    var rating: LibraryPhotoRatingFilter = .all
    var protection: LibraryPhotoProtectionFilter = .all
    var isActive: Bool { format != .all || day != nil || rating != .all || protection != .all }

    func includes(_ photo: MobileTetherWiFiPhoto) -> Bool {
        let marks = photo.importMarks
        guard photo.matches(format), rating.matches(marks.rating), protection.matches(marks.isProtected) else { return false }
        guard let day else { return true }
        return photo.filterDate.map { Calendar.current.isDate($0, inSameDayAs: day) } ?? false
    }
}
#endif
