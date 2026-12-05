import Foundation

struct DesktopSourceCopy: ExpressibleByStringInterpolation, Sendable {
    let english: String
    let key: String
    let arguments: [String]

    init(stringLiteral value: String) {
        english = value
        key = value
        arguments = []
    }

    init(stringInterpolation value: StringInterpolation) {
        english = value.english
        key = value.key
        arguments = value.arguments
    }

    struct StringInterpolation: StringInterpolationProtocol, Sendable {
        var english = ""
        var key = ""
        var arguments: [String] = []

        init(literalCapacity: Int, interpolationCount: Int) {
            english.reserveCapacity(literalCapacity)
            key.reserveCapacity(literalCapacity)
            arguments.reserveCapacity(interpolationCount)
        }

        mutating func appendLiteral(_ literal: String) {
            english += literal
            key += literal
        }

        mutating func appendInterpolation<Value>(_ value: Value) {
            let rendered = "\(value)"
            arguments.append(rendered)
            english += rendered
            key += "{\(arguments.count)}"
        }
    }
}

/// Resources are selected explicitly, so an in-app language change does not need
/// a relaunch or a change to the system language. Each target reads its own bundle.
enum DesktopCopyCatalog {
    // Also locates the correct Resource folder in the standalone macOS XCTest bundle.
    private final class ResourceAnchor {}
    private static let bundled: [String: [String: String]] = {
        let directory = Bundle(for: ResourceAnchor.self).resourceURL?
            .appendingPathComponent("Resources/DesktopCopy", isDirectory: true)
        guard let directory, let source = load("source", at: directory), !source.isEmpty else { return [:] }
        var result: [String: [String: String]] = [:]
        for locale in ["ja", "ko", "de", "fr", "es"] {
            guard let table = load(locale, at: directory), isComplete(table, source: source) else { continue }
            result[locale] = table
        }
        return result
    }()

    static func translations(for locale: String) -> [String: String]? { bundled[locale] }

    private static func load(_ locale: String, at directory: URL) -> [String: String]? {
        let url = directory.appendingPathComponent(locale + ".json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([String: String].self, from: data)
    }

    static func isComplete(_ table: [String: String], source: [String: String]) -> Bool {
        !source.isEmpty && source.keys.allSatisfy {
            guard let value = table[$0] else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private static let placeholder = try? NSRegularExpression(pattern: #"\{([1-9][0-9]*)\}"#)

    static func resolve(_ source: DesktopSourceCopy, fileID: String,
                        translations: [String: String]) -> String {
        let filename = fileID.split(separator: "/").last ?? ""
        let stem = filename.hasSuffix(".swift") ? filename.dropLast(6) : filename
        let qualified = "\(stem)|\(source.key)"
        var selected: String?
        // Only catalogs with grammatically distinct singular copy supply a
        // |one:N form. N identifies the count, not e.g. the photo filename.
        for (index, argument) in source.arguments.enumerated() where argument == "1" {
            let suffix = "|one:\(index + 1)"
            if let variant = translations[qualified + suffix] ?? translations[source.key + suffix] {
                selected = variant
                break
            }
        }
        guard let value = selected ?? translations[qualified] ?? translations[source.key],
              !value.isEmpty else { return source.english }
        guard let placeholder else { return source.english }
        if source.arguments.isEmpty, !value.contains("{") { return value }
        let matches = placeholder.matches(in: value, range: NSRange(value.startIndex..., in: value))
        var seen = Set<Int>()
        var cursor = value.startIndex
        var result = ""
        for match in matches {
            guard let range = Range(match.range, in: value),
                  let numberRange = Range(match.range(at: 1), in: value),
                  let number = Int(value[numberRange]),
                  source.arguments.indices.contains(number - 1) else { return source.english }
            seen.insert(number)
            result += value[cursor..<range.lowerBound] + source.arguments[number - 1]
            cursor = range.upperBound
        }
        guard seen.count == source.arguments.count else { return source.english }
        return result + value[cursor...]
    }
}
