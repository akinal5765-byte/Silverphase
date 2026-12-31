//  AboutWindow.swift — who made this, under what licence, and where the
//  source is.
//
//  **Not a nicety.** Two of the three licences the bundle carries require
//  something visible, and one of them names this screen: CC BY-SA 4.0, on the
//  film and paper profiles, says the attribution must survive "whether the LUT
//  is shipped inside a .cube header, an ICC profile field, an app's About
//  screen, a paid plugin … the form can vary; the information cannot
//  disappear." The GPL requires the licence text and an offer of the
//  corresponding source. So: the credit is on the front, the full texts are
//  one click away, and both are read out of the bundle rather than retyped
//  here — a licence text that drifts from the file beside it is worse than
//  none (HANDOFF-DISTRIBUTION §2.3).

import AppKit
import SwiftUI

struct AboutWindow: View {
    @State private var showing: Licence?

    /// One licence text in the bundle. `body` is read lazily: five files, of
    /// which the GPL alone is 35 kB, and the panel usually shows none of them.
    struct Licence: Identifiable, Sendable {
        let id: String       // the file name
        let titleCopy: @MainActor @Sendable () -> String
        @MainActor var title: String { titleCopy() }
        var url: URL? { AboutWindow.licenceDirectory?.appending(path: id) }
        private var bundledBody: String? { url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } }
        var body: String { bundledBody ?? "\(id) is missing from this build. Run Tools/bundle-licenses.sh." }
        @MainActor var displayBody: String {
            bundledBody ?? T("\(id) is missing from this build. Run Tools/bundle-licenses.sh.", "此版本缺少 \(id)。请运行 Tools/bundle-licenses.sh。", "此版本缺少 \(id)。請執行 Tools/bundle-licenses.sh。")
        }
    }

    /// Where the corresponding source is, and the **one** place that string
    /// lives in the app.
    ///
    /// This is the GPL's written offer, so it is not decoration: a binary
    /// distributed under GPL-3.0 has to tell the person holding it where to
    /// get the source *of that binary*. The shipped `Licenses/README.txt`
    /// carries the same sentence, written by `Tools/bundle-licenses.sh`, and
    /// `LicensingTests` asserts the two agree — they did not, for two product
    /// renames: the panel pointed here and the licence file still pointed at
    /// the upstream project, which is the source of the profiles and not of
    /// this application.
    ///
    /// **If the repository is renamed, change it here and in
    /// `bundle-licenses.sh`, then re-run that script.** GitHub redirects a
    /// renamed repository, so the old link keeps resolving and nothing breaks
    /// loudly — which is exactly why it needs saying.
    static let sourceURL = "https://github.com/akinal5765-byte/Silverphase"
    static let predecessorURL = "https://github.com/JamesQiu2005/SpektraLab"
    /// The same URL as the panel shows it, without the scheme.
    static var sourceLabel: String {
        sourceURL.replacingOccurrences(of: "https://", with: "")
    }

    /// The upstream project: the profiles, the print model and the engine's
    /// science. A different work under a different licence, and the reason
    /// two source links appear on this panel rather than one.
    static let upstreamURL = "https://github.com/andreavolpato/spektrafilm"
    private static let negsURL = "https://github.com/noahhaasis/negs"

    static let licences = [
        Licence(id: "Silverphase-GPL-3.0.txt", titleCopy: { T("GNU GPL v3 — the application and the engine", "GNU GPL v3 · 应用与引擎", "GNU GPL v3 · 應用程式與引擎") }),
        Licence(id: "Profiles-and-LUTs-CC-BY-SA-4.0.txt", titleCopy: { T("CC BY-SA 4.0 — the profiles and the print LUTs", "CC BY-SA 4.0 · 配置与印相 LUT", "CC BY-SA 4.0 · 設定檔與印相 LUT") }),
        Licence(id: "Profiles-and-LUTs-CHANGELOG.txt", titleCopy: { T("What this build changed about the profiles and LUTs", "本版本对配置与 LUT 的更改", "本版本對設定檔與 LUT 的變更") }),
        Licence(id: "SpektraLab-BW-PROFILES-NOTICE.md", titleCopy: { T("Hanze Qiu — black-and-white profiles", "Hanze Qiu · 黑白配置", "Hanze Qiu · 黑白設定檔") }),
        Licence(id: "SpektraLab-CINESTILL-NOTICE.md", titleCopy: { T("SpektraLab — CineStill 800T profile", "SpektraLab · CineStill 800T 配置", "SpektraLab · CineStill 800T 設定檔") }),
        Licence(id: "metal-cpp-Apache-2.0.txt", titleCopy: { "Apache 2.0 — metal-cpp" }),
        Licence(id: "Colour-BSD-3-Clause.txt", titleCopy: { "BSD 3-Clause — Colour Developers" }),
        Licence(id: "Silverphase-Artwork-CC-BY-SA-4.0.txt", titleCopy: { T("CC BY-SA 4.0 — Silverphase artwork", "CC BY-SA 4.0 · Silverphase 美术素材", "CC BY-SA 4.0 · Silverphase 美術素材") }),
        Licence(id: "Silverphase-Artwork-NOTICE.md", titleCopy: { T("Artwork sources and rights boundaries", "美术素材来源与授权范围", "美術素材來源與授權範圍") }),
        Licence(id: "NEGS-PROFILES-NOTICE.md", titleCopy: { T("CC BY-SA 4.0 — Negs camera and print film profiles", "CC BY-SA 4.0 · Negs 拍摄胶片与印片配置", "CC BY-SA 4.0 · Negs 拍攝底片與印片設定檔") }),
        Licence(id: "FOTUFILM_LICENSE.txt", titleCopy: { T("CC BY-SA 4.0 — Fotufilm profiles adapted by Negs", "CC BY-SA 4.0 · 由 Negs 移植的 Fotufilm 配置", "CC BY-SA 4.0 · 由 Negs 移植的 Fotufilm 設定檔") }),
        Licence(id: "Runtime-Data-SOURCES.md", titleCopy: { T("Runtime data sources and provenance", "运行时数据来源与出处", "執行階段資料來源與出處") }),
    ]

    /// `Bundle(for:)`, not `Bundle.main`, for `EngineClient`'s reason: the
    /// unit-test target is standalone, so `Bundle.main` is Xcode's test agent
    /// and every lookup misses.
    static var licenceDirectory: URL? {
        Bundle(for: BundleToken.self).url(forResource: "Licenses", withExtension: nil,
                                          subdirectory: "Resources")
    }
    private final class BundleToken {}

    private static var version: String? {
        Bundle(for: BundleToken.self).object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    private static var versionLabel: String {
        let short = version ?? "?"
        let build = Bundle(for: BundleToken.self).object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let number = build.map { "\(short) (\($0))" } ?? short
        return T("Version \(number)", "版本 \(number)", "版本 \(number)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    credits
                    Divider()
                    licenceList
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 490)
        }
        .frame(width: 460)
        .background(Theme.card)
        .sheet(item: $showing) { licence in
            LicenceSheet(licence: licence) { showing = nil }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 3) {
                Text("Silverphase").font(Theme.Font.of(20, .semibold))
                Text(AboutWindow.versionLabel).font(Theme.Font.sublabel).foregroundStyle(.secondary)
                Text(L(.aboutTagline))
                    .font(Theme.Font.sublabel).foregroundStyle(.secondary)
                if let version = AboutWindow.version {
                    link(T("What's New", "此版本更新", "此版本更新"),
                         AboutWindow.sourceURL + "/releases/tag/macos-v" + version)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(20)
    }

    private var credits: some View {
        VStack(alignment: .leading, spacing: 10) {
            // The one line that says which name belongs to which thing. This
            // app is Silverphase; the engine, the profiles and the LUTs it uses
            // are spektrafilm's, and `SPEKTRAFILM_LICENSE.txt` asks that the
            // product branding be kept apart from the factual reference —
            // which it welcomes. Saying so on the About panel is where that
            // distinction is legible.
            Text(L(.aboutEngine))
                .font(Theme.Font.sublabel).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // The attribution the CC BY-SA licence requires, in the form it
            // suggests: author, canonical source, licence.
            VStack(alignment: .leading, spacing: 2) {
                Text(L(.aboutCreditsProfiles))
                    .font(Theme.Font.groupHeader).foregroundStyle(Theme.text)
                Text(T("Andrea Volpato — licensed CC BY-SA 4.0", "Andrea Volpato · 采用 CC BY-SA 4.0 许可", "Andrea Volpato · 採用 CC BY-SA 4.0 授權"))
                    .font(Theme.Font.sublabel).foregroundStyle(.secondary)
                link(AboutWindow.upstreamURL.replacingOccurrences(of: "https://", with: ""),
                     AboutWindow.upstreamURL)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(T("Hanze Qiu — SpektraLab, engine port and B&W profiles", "Hanze Qiu · SpektraLab、引擎移植与黑白配置", "Hanze Qiu · SpektraLab、引擎移植與黑白設定檔"))
                    .font(Theme.Font.groupHeader).foregroundStyle(Theme.text)
                link(AboutWindow.predecessorURL.replacingOccurrences(of: "https://", with: ""),
                     AboutWindow.predecessorURL)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(T("Experimental film profiles", "实验胶片配置", "實驗膠片設定檔"))
                    .font(Theme.Font.groupHeader).foregroundStyle(Theme.text)
                Text(T("MUAStudio’s Fotufilm, adapted by Noah Haasis in Negs · CC BY-SA 4.0",
                       "MUAStudio 的 Fotufilm，由 Noah Haasis 在 Negs 中转换 · CC BY-SA 4.0",
                       "MUAStudio 的 Fotufilm，由 Noah Haasis 在 Negs 中轉換 · CC BY-SA 4.0"))
                    .font(Theme.Font.sublabel).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                link("Negs", AboutWindow.negsURL)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(L(.aboutCreditsApp))
                    .font(Theme.Font.groupHeader).foregroundStyle(Theme.text)
                // The GPL's written offer, and the only form of it that is
                // any use: a place to get the code. It points at this
                // application's own repository, which is the work the GPL
                // covers — the upstream link above covers the profiles.
                Text(L(.aboutLicenceBody))
                    .font(Theme.Font.sublabel).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                link(AboutWindow.sourceLabel, AboutWindow.sourceURL)
            }
            Text(L(.aboutLutBody))
                .font(Theme.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
    }

    private var licenceList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L(.aboutLicences)).font(Theme.Font.groupHeader).foregroundStyle(Theme.text)
            ForEach(AboutWindow.licences) { licence in
                Button { showing = licence } label: {
                    HStack(spacing: 6) {
                        Text(licence.title).font(Theme.Font.listItem).foregroundStyle(Theme.text)
                            .lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.system(size: Theme.Metric.rowChevron))
                            .foregroundStyle(Theme.dim)
                    }
                    .frame(height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if let dir = AboutWindow.licenceDirectory {
                Button(L(.aboutShowLicenceFiles)) {
                    NSWorkspace.shared.activateFileViewerSelecting([dir])
                }
                .buttonStyle(.link).font(Theme.Font.caption)
            } else {
                // Said rather than hidden: a build with no licence texts is a
                // build that should not have been made.
                Text(L(.aboutNoLicences))
                    .font(Theme.Font.caption).foregroundStyle(Theme.accent)
            }
        }
        .padding(20)
    }

    private func link(_ label: String, _ url: String) -> some View {
        Button(label) { if let u = URL(string: url) { NSWorkspace.shared.open(u) } }
            .buttonStyle(.link).font(Theme.Font.sublabel)
    }
}

/// One licence, in full, selectable and scrollable.
///
/// Rendered in the app rather than handed to TextEdit: a signed, notarised
/// bundle's resources are read-only and opening them in another app is one
/// more thing that can fail on a stranger's machine, when the obligation is
/// simply that the text be *available*.
private struct LicenceSheet: View {
    let licence: AboutWindow.Licence
    let dismiss: () -> Void
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(licence.title).font(Theme.Font.of(13, .semibold))
            ScrollView {
                Text(text)
                    .font(Theme.Font.mono)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .background(Theme.well, in: RoundedRectangle(cornerRadius: 4))
            HStack {
                if let url = licence.url {
                    Button(L(.aboutShowInFinder)) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .buttonStyle(.link).font(Theme.Font.caption)
                }
                Spacer()
                // **The one primary on this page**, and it wears the app's
                // primary rank rather than AppKit's default bezel: a bare
                // `Button` in this window drew the system button, which was
                // the only control in the application not on the theme (button
                // audit 2026-09-23).
                Button(L(.aboutDone), action: dismiss)
                    .buttonStyle(.primarySurface)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 640, height: 520)
        .task { text = licence.displayBody }
    }
}
