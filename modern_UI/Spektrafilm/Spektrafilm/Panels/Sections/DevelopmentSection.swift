import SwiftUI

// Development is shared by all routes. A process change only replaces the steps below it.
struct DevelopmentSection: View {
    @Bindable var session: Session

    var body: some View {
        PanelSection(L(.sectionDevelopment), key: "development", menu: {
            AnyView(Button(L(.helpResetDevelopment)) {
                var p = session.params
                p.developmentContrast = 1
                session.params = p
            })
        }) {
            RailRows {
                ScrubSlider(label: L(.developmentContrast),
                            value: Binding(get: { session.params.developmentContrast },
                                           set: { var p = session.params; p.developmentContrast = $0; session.params = p }),
                            range: 0.5...1.5, zero: 1, snap: 0.05,
                            format: { String(format: "%.2f×", $0) })
            }
        }
    }
}

struct EmulsionSection: View {
    @Bindable var session: Session

    var body: some View {
        InspectorSubblock(title: T("Emulsion", "乳剂特性", "乳劑特性"), menu: {
            AnyView(Button(T("Reset Emulsion", "重置乳剂特性", "重設乳劑特性")) {
                var p = session.params
                p.colorSeparation = 1
                p.effects.couplersActive = true
                session.params = p
            })
        }) {
            RailRows {
                ToggleRow(label: L(.filmCouplers),
                          isOn: Binding(get: { !session.filmIsMonochrome && session.params.effects.couplersActive },
                                        set: { var p = session.params; p.effects.couplersActive = $0; session.params = p }))
                    .disabled(session.filmIsMonochrome)
                    .help(T("Colour couplers do not apply to these monochrome models.", "这些黑白模型不使用彩色耦合剂。", "這些黑白模型不使用彩色耦合劑。"))
                ScrubSlider(label: L(.developmentColorSeparation),
                            value: Binding(get: { session.params.colorSeparation },
                                           set: { var p = session.params; p.colorSeparation = $0; session.params = p }),
                            // Across 20 filming stocks the first DIR inverse
                            // loses monotonicity at 1.473 (Portra 800 Push 2).
                            range: 0...1.4, zero: 1, snap: 0.05,
                            format: { String(format: "%.2f×", $0) })
                    .disabled(!session.params.effects.couplersActive || session.filmIsMonochrome)
            }
        }
    }
}
