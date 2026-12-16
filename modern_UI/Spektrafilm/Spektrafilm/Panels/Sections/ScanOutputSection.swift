//  ScanOutputSection.swift — controls applied after the paper image exists.
//
//  Paper glare and highlight expansion affect the scanned/output image, not
//  the enlarger exposure that forms the paper image. Keeping them in their own
//  stage makes the right rail follow the physical process from capture to
//  output without changing either control's engine field.

import SwiftUI

struct ScanOutputSection: View {
    @MainActor enum Copy {
        static var scanSharpening: String { T("Scan Sharpening", "扫描锐化", "掃描銳化") }
    }

    @Bindable var session: Session

    var body: some View {
        PanelSection(L(.sectionOutput), key: "output", initiallyExpanded: false,
                     blockTitle: T("Scan Rendering", "扫描呈现", "掃描呈現"),
                     menu: { AnyView(resetItem) }) {
            VStack(spacing: 0) {
                scanControls.disabled(!session.params.rendersFilmColour)
#if SILVERPHASE_FILM_DAMAGE_LAB
                FilmDamageSection(session: session)
#endif
            }
        }
    }

    private var scanControls: some View {
        RailRows {
            ToggleRow(label: Copy.scanSharpening,
                      isOn: param(\.scannerSharpeningActive),
                      enabled: !session.digitalIntermediateActive,
                      reason: T("Digital Intermediate bypasses scanner sharpening.", "数字中间片不应用扫描锐化。", "數位中間片不應用掃描銳化。"),
                      help: T("Enhances edge contrast during scanning. 1× preserves the original strength; turn off to leave sharpening to another editor.",
                              "在扫描阶段增强边缘反差。1× 保留原有强度；可关闭后交给其他软件做最终锐化。", "在掃描階段增強邊緣反差。1× 保留原有強度；可關閉後交給其他軟體做最終銳化。"))
            ScrubSlider(label: T("Sharpening Strength", "锐化强度", "銳化強度"),
                        value: Binding(get: { session.params.scannerSharpeningStrength },
                                       set: { var p = session.params; p.scannerSharpeningStrength = $0; session.params = p }),
                        range: FilmParams.scannerSharpeningRange, zero: 1, snap: 0.1,
                        format: { String(format: "%.1f×", $0) },
                        disabled: !session.params.scannerSharpeningActive || session.digitalIntermediateActive)
            ToggleRow(label: L(.filmGlare),
                      isOn: param(\.glareActive),
                      enabled: !session.params.scanFilm && !session.digitalIntermediateActive,
                      reason: L(.reasonPaperGlareDisabledInScanFilm),
                      help: L(.paperGlareHelp))
            ScrubSlider(label: L(.filmGlareStrength),
                        value: Binding(get: { session.params.effects.glare },
                                       set: { var p = session.params; p.effects.glare = $0; session.params = p }),
                        range: EffectStrengths.glareRange, zero: 1, snap: 0.1,
                        format: { String(format: "%.1f×", $0) },
                        disabled: !session.params.glareActive || session.params.scanFilm || session.digitalIntermediateActive)
            ToggleRow(label: L(.printEDR),
                      isOn: Binding(get: { !session.paperIsMonochrome && session.params.extendedDynamicRange },
                                    set: { var p = session.params; p.extendedDynamicRange = $0; session.params = p }),
                      labelFont: Theme.Font.edrLabel,
                      enabled: !session.params.scanFilm && !session.digitalIntermediateActive && !session.paperIsMonochrome,
                      reason: session.paperIsMonochrome ? T("The B&W paper has no calibrated highlight expansion.", "黑白相纸没有标定的高光扩展曲线。", "黑白相紙沒有標定的高光擴展曲線。") : L(.reasonEDRDisabledInScanFilm),
                      sublabel: L(.statusEDRScope),
                      help: L(.highlightExpansionHelp))
        }
    }

    private var resetItem: some View {
        Button(T("Reset this section", "重置本节", "重設本節")) { reset() }
    }

    private func reset() {
        var p = session.params
        p.glareActive = true
        p.effects.glare = 1
        p.scannerSharpeningActive = FilmParams.default.scannerSharpeningActive
        p.scannerSharpeningStrength = 1
        p.extendedDynamicRange = false
        session.params = p
    }

    private func param(_ keyPath: WritableKeyPath<FilmParams, Bool>) -> Binding<Bool> {
        Binding(get: { session.params[keyPath: keyPath] },
                set: { var p = session.params; p[keyPath: keyPath] = $0; session.params = p })
    }
}

#if SILVERPHASE_FILM_DAMAGE_LAB
/// Keep the scan itself independent: sharpening, glare, and print highlights
/// don't belong to the experimental ageing controls or reset with them.
struct FilmDamageSection: View {
    @MainActor enum Copy {
        static var damage: String { T("Film Damage", "胶片瑕疵", "膠片瑕疵") }
        static var dust: String { T("Dust & Fibres", "灰尘与毛发", "灰塵與毛髮") }
        static var cleanliness: String { T("Scan Cleanliness", "扫描洁净度", "掃描潔淨度") }
        static var scratches: String { T("Scratches", "划痕", "刮痕") }
        static var advance: String { T("Film Advance", "过片方向", "過片方向") }
    }

    @Bindable var session: Session

    var body: some View {
        let availability = FilmDamageControlState(settings: session.params.filmDamage,
                                                  canApply: session.canApplyFilmDamage)
        InspectorSubblock(title: Copy.damage,
                          status: T("Experimental", "实验", "實驗"),
                          menu: { AnyView(resetItem) }) {
            RailRows {
                damageToggle(Copy.dust, setting: \.dust)
                if availability.showsCleanliness {
                    scanCleanlinessPicker
                }
                damageToggle(Copy.scratches, setting: \.scratches)
                if availability.showsDirection {
                    filmDirectionPicker
                }
                regenerateButton(availability)
            }
        }
    }

    private var resetItem: some View {
        Button(T("Reset this section", "重置本节", "重設本節")) {
            var p = session.params
            p.filmDamage = .init(atlasVersion: p.filmDamage.atlasVersion)
            session.params = p
        }
    }

    private func damageToggle(_ title: String, setting: WritableKeyPath<FilmDamageSettings, Bool>) -> some View {
        let enabled = session.canApplyFilmDamage
        let selection = damage(setting)
        return ToggleRow(label: title, isOn: selection, enabled: enabled, reason: damageUnavailable)
            .accessibilityRepresentation {
                Toggle(title, isOn: selection)
                    .disabled(!enabled)
            }
    }

    private var damageUnavailable: String {
        if !session.renderer.filmDamageResourcesAvailable(for: session.params.filmDamage.effectiveAtlasVersion) {
            return T("Film damage resources are missing or invalid.", "缺少有效的胶片瑕疵素材。", "缺少有效的膠片瑕疵素材。")
        }
        return T("Requires a positive image without a film edge in the default working colour space.",
                 "只适用于默认工作色域下未加片边的正像。", "只適用於預設工作色域下未加片邊的正像。")
    }

    private var scanCleanlinessPicker: some View {
        PillMenu(label: Copy.cleanliness,
                 options: FilmDamageSettings.Cleanliness.allCases.map(Optional.some),
                 title: scanCleanlinessTitle,
                 selection: damage(\.scanCleanliness),
                 labelWidth: pickerLabelWidth,
                 enabled: session.canApplyFilmDamage, reason: damageUnavailable)
            .modifier(DisabledReason(show: session.canApplyFilmDamage, reason:
                T("Changes the amount of dust and fibres, not scratches or sharpness.",
                  "只调节灰尘和毛发的数量，不影响划痕或锐度。", "只調節灰塵和毛髮的數量，不影響刮痕或銳利度。")))
    }

    private var filmDirectionPicker: some View {
        PillMenu(label: Copy.advance,
                 options: [0, 1, 2],
                 title: filmDirectionTitle,
                 selection: damage(\.direction),
                 labelWidth: pickerLabelWidth,
                 enabled: session.canApplyFilmDamage, reason: damageUnavailable)
            .modifier(DisabledReason(show: session.canApplyFilmDamage, reason:
                T("Relative to the upright photo before cropping or rotation. In Automatic, 135 follows the original frame’s long axis.",
                  "以裁切和旋转前的正向画面为准。135 的自动方向沿原图长边。", "以裁切和旋轉前的正向畫面為準。135 的自動方向沿原圖長邊。")))
    }

    // Keep the ordinary full-width PillMenu geometry. The parent/child
    // relationship is shown by the row order, not another rail inset.
    // Match the two menus' value column and keep localized labels readable.
    private var pickerLabelWidth: CGFloat {
        let standardWidth: CGFloat
        switch Localization.shared.resolved {
        case .japanese, .korean, .simplifiedChinese, .traditionalChinese: standardWidth = 102
        default: standardWidth = 132
        }
        return standardWidth * InterfaceScaleStore.shared.scale.factor / InterfaceScale.standard.factor
    }

    private func scanCleanlinessTitle(_ level: FilmDamageSettings.Cleanliness?) -> String {
        switch level {
        case .clean: T("Clean", "洁净", "潔淨")
        case .standard: T("Standard", "标准", "標準")
        case .moreTraces: T("More Traces", "保留更多痕迹", "保留更多痕跡")
        case nil: T("Choose…", "选择…", "選擇…")
        }
    }

    private func filmDirectionTitle(_ direction: Int) -> String {
        switch direction {
        case 1: T("Horizontal", "横向", "橫向")
        case 2: T("Vertical", "纵向", "縱向")
        default: T("Automatic", "自动", "自動")
        }
    }

    private func regenerateButton(_ availability: FilmDamageControlState) -> some View {
        Button {
            let current = session.params.filmDamage
            let live = FilmDamageControlState(settings: current, canApply: session.canApplyFilmDamage)
            guard let next = live.replacementSeed(for: current.seed) else { return }
            damage(\.seed).wrappedValue = next
        } label: {
            Label(T("Regenerate", "重新生成", "重新產生"), systemImage: "arrow.clockwise")
        }
        .buttonStyle(.surface)
        .disabled(!availability.canRegenerate)
        .help(T("Generate a new layout for the active effects.", "为已启用的效果重新排列痕迹。", "為已啟用的效果重新排列痕跡。"))
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func damage<Value>(_ keyPath: WritableKeyPath<FilmDamageSettings, Value>) -> Binding<Value> {
        Binding(get: { session.params.filmDamage[keyPath: keyPath] },
                set: { value in
                    guard session.canApplyFilmDamage else { return }
                    var p = session.params
                    p.filmDamage[keyPath: keyPath] = value
                    session.params = p
                })
    }
}

struct FilmDamageControlState: Equatable {
    let showsCleanliness: Bool
    let showsDirection: Bool
    let canRegenerate: Bool

    init(settings: FilmDamageSettings, canApply: Bool) {
        showsCleanliness = settings.dust
        showsDirection = settings.scratches
        canRegenerate = canApply && (settings.dust || settings.scratches)
    }

    func replacementSeed(for current: UInt32,
                         draw: () -> UInt32 = { UInt32.random(in: 1...UInt32.max) }) -> UInt32? {
        guard canRegenerate else { return nil }
        var next = draw()
        while next == current { next = draw() }
        return next
    }
}
#endif
