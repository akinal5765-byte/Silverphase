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
#if SILVERPHASE_FILM_DAMAGE_LAB
                ToggleRow(label: T("Dust & Fibres", "灰尘与毛发", "灰塵與毛髮"),
                          isOn: damage(\.dust), enabled: session.canApplyFilmDamage, reason: damageUnavailable)
                ToggleRow(label: T("Scratches", "划痕", "刮痕"),
                          isOn: damage(\.scratches), enabled: session.canApplyFilmDamage, reason: damageUnavailable)
                if session.params.filmDamage.dust && session.params.filmFrame == "135" {
                    Picker(T("135 density trial", "135 密度对照", "135 密度對照"),
                           selection: Binding(
                            get: { session.params.filmDamage.effectiveDensityTrial },
                            set: { damage(\.densityTrial).wrappedValue = $0 == 0 ? nil : $0 })) {
                        Text(T("Reference", "原版", "原版")).tag(0)
                        Text(T("Sparse (20%)", "稀疏（20%）", "稀疏（20%）")).tag(1)
                        Text(T("Moderate (40%)", "中等（40%）", "中等（40%）")).tag(2)
                    }.disabled(!session.canApplyFilmDamage)
                      .help(T("Candidate count only; visible dust varies by scene and output size.",
                              "只调整候选点数，可见数量随照片和输出尺寸变化。",
                              "只調整候選點數，可見數量隨照片與輸出尺寸變化。"))
                }
                if session.params.filmDamage.scratches {
                    Picker(T("Film advance", "过片方向", "過片方向"), selection: damage(\.direction)) {
                        Text(T("Automatic", "自动", "自動")).tag(0)
                        Text(T("Horizontal", "横向", "橫向")).tag(1)
                        Text(T("Vertical", "纵向", "縱向")).tag(2)
                    }.disabled(!session.canApplyFilmDamage)
                      .help(T("The direction is relative to the upright original, before editing. 135 uses the original frame’s long axis in Automatic.",
                              "方向以裁切和旋转前的原图为准。135 自动沿原图的长边。", "方向以裁切和旋轉前的原圖為準。135 自動沿原圖的長邊。"))
                }
                if session.params.filmDamage.dust || session.params.filmDamage.scratches {
                    Button(T("Regenerate", "重新生成", "重新產生")) {
                        damage(\.seed).wrappedValue = UInt32.random(in: 1...UInt32.max)
                    }.buttonStyle(.borderless).disabled(!session.canApplyFilmDamage)
                }
#endif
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
#if SILVERPHASE_FILM_DAMAGE_LAB
        p.filmDamage = .init()
#endif
        session.params = p
    }

#if SILVERPHASE_FILM_DAMAGE_LAB
    private var damageUnavailable: String {
        if !session.renderer.filmDamageResourcesAvailable {
            return T("Film damage resources are missing or invalid.", "缺少有效的胶片瑕疵素材。", "缺少有效的膠片瑕疵素材。")
        }
        return T("Requires a positive image without a film edge in this build.",
          "此开发版仅支持未加片边的正像。", "此開發版僅支援未加片邊的正像。")
    }

    private func damage<Value>(_ keyPath: WritableKeyPath<FilmDamageSettings, Value>) -> Binding<Value> {
        Binding(get: { session.params.filmDamage[keyPath: keyPath] },
                set: { var p = session.params; p.filmDamage[keyPath: keyPath] = $0; session.params = p })
    }
#endif

    private func param(_ keyPath: WritableKeyPath<FilmParams, Bool>) -> Binding<Bool> {
        Binding(get: { session.params[keyPath: keyPath] },
                set: { var p = session.params; p[keyPath: keyPath] = $0; session.params = p })
    }
}
