/// Validated, read-only marks attached to one transferred original.
/// Missing or unrecognized values leave the local defaults untouched.
struct MobileImportedPhotoMarks: Equatable, Sendable {
    var rating: Int?
    var isProtected: Bool?

    init(ratingRaw: UInt32? = nil, protectRaw: UInt32? = nil) {
        rating = ratingRaw.flatMap { (0...5).contains($0) ? Int($0) : nil }
        switch protectRaw {
        case 0: isProtected = false
        case 1: isProtected = true
        default: isProtected = nil
        }
    }
}

/// Common still-photo mark filters. An absent camera field is not a zero value.
enum LibraryPhotoRatingFilter: Hashable {
    case all, unrated, atLeast(Int)

    static let choices: [Self] = [.all, .unrated] + (1...5).map(Self.atLeast)
    func matches(_ rating: Int?) -> Bool {
        switch self {
        case .all: true
        case .unrated: rating == 0
        case .atLeast(let minimum): rating.map { $0 >= minimum } ?? false
        }
    }
}

enum LibraryPhotoProtectionFilter: CaseIterable, Hashable {
    case all, locked, unlocked

    func matches(_ value: Bool?) -> Bool {
        switch self {
        case .all: true
        case .locked: value == true
        case .unlocked: value == false
        }
    }
}
