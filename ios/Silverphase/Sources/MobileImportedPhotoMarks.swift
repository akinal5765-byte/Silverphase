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
