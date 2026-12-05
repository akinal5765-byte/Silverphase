// Silverphase switches its own editor language without relaunching.
// System-owned panels follow the system language.

import Foundation
import Observation

/// A language this app has copy for.
///
/// The two Chinese cases are separate languages rather than two spellings of
/// one. That is a statement about the table, not about linguistics: there is no
/// `zh` entry whose script is decided at draw time, because every dependent
/// string — the terminology in `design/UI-SPEC.md`'s table included — has to be
/// chosen per case. See `Strings.swift`.
enum Language: String, CaseIterable, Sendable {
    case english
    case simplifiedChinese
    case traditionalChinese
    case japanese, korean, german, french, spanish

    nonisolated var catalogLocale: String? {
        switch self {
        case .english, .simplifiedChinese, .traditionalChinese: nil
        case .japanese: "ja"
        case .korean: "ko"
        case .german: "de"
        case .french: "fr"
        case .spanish: "es"
        }
    }

    nonisolated var isAvailable: Bool {
        guard let catalogLocale else { return true }
        return DesktopCopyCatalog.translations(for: catalogLocale) != nil
    }
}

/// What the Settings menu offers: fully bundled languages plus "whatever the
/// system says" — which is the default, and which is not the same thing as
/// English.
enum LanguageSetting: String, CaseIterable, Sendable {
    case system, english, simplifiedChinese, traditionalChinese, japanese, korean, german, french, spanish

    static var allCases: [Self] {
        [.system, .english, .simplifiedChinese, .traditionalChinese, .japanese, .korean, .german, .french, .spanish]
            .filter { $0.explicit?.isAvailable ?? true }
    }

    /// The menu's own label.
    ///
    /// Every language case is written **in its own language** and never in the
    /// active one. A language menu is the one menu a user reaches for *because*
    /// the current language is wrong, so "Simplified Chinese" rendered in a
    /// language its reader cannot read is the one label guaranteed not to help.
    /// Only `.system` follows the active language, because it has no language
    /// of its own to be written in.
    ///
    /// The active language is passed in rather than read from
    /// `Localization.shared` here. `PillMenu` takes a plain `(T) -> String`, so
    /// a closure that touched main-actor state could not be built inside a
    /// view's body without a concurrency error; taking the value as an
    /// argument keeps this a pure function of its inputs, which is also what
    /// makes it checkable without a running app.
    ///
    /// The three fixed names are literals here rather than table entries: they
    /// are the *names of languages*, and the table's job is copy that changes
    /// meaning under translation. `.system` has no such name of its own, so it
    /// is the one that lives in the table and follows the active language.
    ///
    /// The script tags in the Chinese labels are not decoration. Someone whose
    /// system is set to `zh-HK` and who is looking at an interface they cannot
    /// read needs to know which of the two Chinese entries is theirs, and
    /// 简体中文 / 繁體中文 is the shortest honest answer; `zh-Hans` / `zh-Hant`
    /// is what the rest of the system calls them, and someone who has been
    /// through a language picker before recognises it.
    nonisolated func label(in active: Language) -> String {
        switch self {
        case .system:
            return L(.languageFollowSystem, in: active)
        case .english: return "English"
        case .simplifiedChinese: return "简体中文 (zh-Hans)"
        case .traditionalChinese: return "繁體中文 (zh-Hant)"
        case .japanese: return "日本語"
        case .korean: return "한국어"
        case .german: return "Deutsch"
        case .french: return "Français"
        case .spanish: return "Español"
        }
    }

    /// The language this setting asks for, or `nil` when it defers to the
    /// system. The one place the setting and the language are related; both
    /// `Localization.resolved` and `label(in:)` read it rather than repeating
    /// the switch, so a fourth language arrives in one place.
    nonisolated var explicit: Language? {
        switch self {
        case .system: nil
        case .english: .english
        case .simplifiedChinese: .simplifiedChinese
        case .traditionalChinese: .traditionalChinese
        case .japanese: .japanese
        case .korean: .korean
        case .german: .german
        case .french: .french
        case .spanish: .spanish
        }
    }
}

/// The language setting, and the observable every localized string reads.
///
/// `@Observable` rather than a plain singleton, and that is load-bearing
/// rather than stylistic: `L(_:)` reads `resolved` from this object inside a
/// view's body, so SwiftUI records the dependency and a change to `language`
/// repaints every view that draws a string. A plain `static var` would compile,
/// would look right, and would leave every label in the window in the old
/// language until something else happened to invalidate it.
@MainActor
@Observable
final class Localization {
    static let shared = Localization()

    /// What the user picked. Persisted under `ui2.language` — the same `ui2.`
    /// namespace as the rest of this window's state (`Session.uiKey`), so it
    /// travels with the other interface settings rather than starting a
    /// second, parallel convention.
    ///
    /// Assigning it does not touch any view: the views read `resolved` during
    /// their own body, and `@Observable` tells them to re-run.
    var language: LanguageSetting {
        didSet {
            guard language != oldValue else { return }
            defaults.set(language.rawValue, forKey: Keys.language)
        }
    }

    /// The language copy is actually drawn in.
    ///
    /// Computed, not stored: it is a function of the setting and the system,
    /// and a stored copy would be a second source of truth for a question that
    /// already has one. It reads `self.language`, which is what registers the
    /// `@Observable` dependency — a stored property would work too, but this
    /// keeps the derivation in one place.
    var resolved: Language {
        if let explicit = language.explicit, explicit.isAvailable { return explicit }
        return Self.resolve(Self.systemPreferredLanguages)
    }

    /// The user's preferred languages, read **once**.
    ///
    /// `Locale.preferredLanguages` is a preferences read, not a constant, and
    /// `resolved` is on the path of every text view in the editor — a drag
    /// re-evaluates a rail sixty times a second, and each pass would pay for
    /// the same answer. `static let` is initialized once, lazily. The cost is
    /// that a system language change mid-session is not followed; on macOS it
    /// is not followed by anything else either, and the setting is re-read on
    /// the next launch.
    ///
    /// macOS permission prompts follow the system language; the editor may override it.
    private nonisolated static let systemPreferredLanguages = Locale.preferredLanguages

    /// Failure messages are also produced on decoder/export queues, sometimes before
    /// the first view appears. Read the persisted preference there (UserDefaults is
    /// thread-safe); keep normal, high-frequency UI lookup on the observable property.
    nonisolated static var diagnosticLanguage: Language {
        if let name = UserDefaults.standard.string(forKey: Keys.language),
           let explicit = LanguageSetting(rawValue: name)?.explicit, explicit.isAvailable { return explicit }
        return resolve(systemPreferredLanguages)
    }

    private let defaults: UserDefaults

    private enum Keys {
        static let language = Session.uiKey + "language"
    }

    /// `defaults` is injectable for the same reason `Diagnostics`' is: a test
    /// can write a setting and read back what the app would do with it without
    /// disturbing the real one.
    init(defaults: UserDefaults = .standard) {
        // `defaults` is assigned before `language` because the `didSet` above
        // may run during this call — `@Observable` rewrites the stored
        // property into a computed one, and the compiler's "observers do not
        // run during initialization" rule does not survive that rewriting.
        // (The same rewriting is why a `didSet` that assigns to *itself*
        // recurses; this one writes to `defaults` and to nothing else.)
        self.defaults = defaults
        let stored = defaults.string(forKey: Keys.language)
            .flatMap(LanguageSetting.init(rawValue:)) ?? .system
        language = stored
    }

    // MARK: - resolution

    /// Which language a preference list resolves to.
    ///
    /// The list is walked in order and the **first tag this app has copy for**
    /// wins — the system's own rule, and the reason the check is per-tag rather
    /// than a scan of the whole list.
    ///
    /// A traditional-Chinese tag is no longer a near-miss for Simplified: since
    /// 2026-11-10 the app has `zh-Hant` copy of its own, so `["zh-Hant"]` alone
    /// reaches Traditional, and `["zh-Hant", "zh-Hans"]` reaches Traditional on
    /// its first tag and never looks at the second. What has *not* changed is
    /// that the two scripts are never substituted for each other: a tag is
    /// answered by the language it names or by nothing.
    ///
    /// Pure and `nonisolated` on purpose: every branch below is checkable by
    /// passing a list of tags, without a running app or a system to configure.
    nonisolated static func resolve(_ preferred: [String],
                                    isAvailable: (Language) -> Bool = { $0.isAvailable }) -> Language {
        for tag in preferred {
            if let match = match(tag), isAvailable(match) { return match }
        }
        return .english
    }

    /// One tag, or `nil` when it names a language this app has no copy for.
    private nonisolated static func match(_ tag: String) -> Language? {
        let parts = tag.lowercased()
            .split(whereSeparator: { $0 == "-" || $0 == "_" })
            .map(String.init)
        guard let primary = parts.first else { return nil }
        switch primary {
        case "en":
            return .english
        case "ja": return .japanese
        case "ko": return .korean
        case "de": return .german
        case "fr": return .french
        case "es": return .spanish
        case "zh":
            // Script beats region when both are present: `zh-Hans-TW` is
            // Simplified and `zh-Hant-CN` is Traditional. A tag that names a
            // script is a direct statement of which one the reader wants, so
            // it is answered before the region is consulted at all.
            if parts.contains("hant") { return .traditionalChinese }
            if parts.contains("hans") { return .simplifiedChinese }
            // No script given, so the region decides. `zh-TW`, `zh-HK` and
            // `zh-MO` are the traditional regions and are now answered
            // directly rather than falling through — macOS writes a bare
            // `zh-TW` for a system whose language list came from a region
            // picker, and that is as clear a statement of preference as
            // `zh-Hant` is.
            if parts.contains("tw") || parts.contains("hk") || parts.contains("mo") {
                return .traditionalChinese
            }
            // Bare `zh` and the remaining regions: Simplified. macOS writes a
            // bare `zh` when the script is unstated, and Simplified is the
            // majority reading of an unstated `zh`.
            return .simplifiedChinese
        default:
            return nil
        }
    }
}
