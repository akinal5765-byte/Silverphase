#if SILVERPHASE_APP && DEBUG
import Foundation

/// Catalogue formats are known at listing time; determining them must never
/// require downloading a thumbnail or original.
enum MobileTetherPhotoFormat: String, CaseIterable, Identifiable {
    case all, raw, jpeg, heif, other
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
        case .all, .other: nil
        case .raw: "RAW"
        case .jpeg: "JPEG"
        case .heif: "HEIF"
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
        guard format.matches(photo.name), rating.matches(marks.rating), protection.matches(marks.isProtected) else { return false }
        guard let day else { return true }
        return photo.filterDate.map { Calendar.current.isDate($0, inSameDayAs: day) } ?? false
    }
}
#endif
