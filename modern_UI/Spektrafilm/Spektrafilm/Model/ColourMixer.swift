import SwiftUI

/// The raw names are persistent recipe keys on both platforms.
enum MixerBand: String, CaseIterable, Identifiable {
    case red, orange, yellow, green, aqua, blue, purple, magenta

    var id: Self { self }
    func key(_ axis: MixerAxis) -> String { "hsl_\(rawValue)_\(axis.rawValue)" }
    var keys: [String] { MixerAxis.allCases.map(key) }
    static let allKeys = allCases.flatMap(\.keys)

    @MainActor var title: String {
        switch self {
        case .red: T("Red", "红色", "紅色")
        case .orange: T("Orange", "橙色", "橙色")
        case .yellow: T("Yellow", "黄色", "黃色")
        case .green: T("Green", "绿色", "綠色")
        case .aqua: T("Aqua", "青色", "青色")
        case .blue: T("Blue", "蓝色", "藍色")
        case .purple: T("Purple", "紫色", "紫色")
        case .magenta: T("Magenta", "洋红", "洋紅")
        }
    }

    var colour: Color {
        switch self {
        case .red: Color(red: 0.97, green: 0.28, blue: 0.23)
        case .orange: Color(red: 1, green: 0.57, blue: 0.15)
        case .yellow: Color(red: 1, green: 0.85, blue: 0.19)
        case .green: Color(red: 0.28, green: 0.79, blue: 0.34)
        case .aqua: Color(red: 0.16, green: 0.81, blue: 0.78)
        case .blue: Color(red: 0.22, green: 0.48, blue: 1)
        case .purple: Color(red: 0.65, green: 0.36, blue: 0.97)
        case .magenta: Color(red: 0.95, green: 0.26, blue: 0.66)
        }
    }
}

enum MixerAxis: String, CaseIterable, Identifiable {
    case hue, saturation, lightness
    var id: Self { self }

    @MainActor var title: String {
        switch self {
        case .hue: T("Hue", "色相", "色相")
        case .saturation: T("Saturation", "饱和度", "飽和度")
        case .lightness: T("Lightness", "明度", "明度")
        }
    }
}

struct MixerBandPicker: View {
    @Binding var selection: MixerBand
    let modified: (MixerBand) -> Bool
    let reset: () -> Void

    private var labelColour: Color {
#if os(macOS)
        Theme.Ink.secondary
#else
        MobileStyle.secondaryText
#endif
    }

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 0) {
                ForEach(MixerBand.allCases) { band in
                    Button { selection = band } label: {
                        Circle().fill(band.colour)
                            .frame(width: 20, height: 20)
                            .overlay {
                                if modified(band) {
                                    Circle().fill(.black.opacity(0.65)).frame(width: 5, height: 5)
                                }
                            }
                            .overlay {
                                if selection == band {
                                    Circle().stroke(labelColour, lineWidth: 1.5).padding(-3)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(band.title)
                    .accessibilityIdentifier("mixer.\(band.rawValue)")
                    .accessibilityAddTraits(selection == band ? .isSelected : [])
                }
            }
            HStack {
                Text(selection.title).fontWeight(.medium)
                Spacer()
                Button(T("Reset Colour", "重置此颜色", "重置此顏色"), action: reset)
                    .buttonStyle(.plain).foregroundStyle(labelColour)
                    .disabled(!modified(selection))
            }
            .font(.callout).foregroundStyle(labelColour)
        }
    }
}

#if os(macOS)
struct ColourMixerSection: View {
    @Bindable var session: Session
    @State private var band = MixerBand.red

    var body: some View {
        PanelSection(T("Colour Mixer", "色彩混合器", "色彩混合器"), key: "colourMixer",
                     blockTitle: T("Colour Mixer", "色彩混合器", "色彩混合器"), menu: { AnyView(
                        Button(T("Reset Mixer", "重置混合器", "重置混合器")) {
                            var p = session.params
                            p.hsl = [:]
                            p.hslEnabled = true
                            session.params = p
                        }
                     ) }) {
            RailRows {
                ToggleRow(label: "HSL", isOn: $session.params.hslEnabled)
                MixerBandPicker(selection: $band, modified: { colour in
                    colour.keys.contains { session.params.hsl[$0, default: 0] != 0 }
                }, reset: {
                    var p = session.params
                    for key in band.keys { p.hsl[key] = nil }
                    session.params = p
                })
                ForEach(MixerAxis.allCases) { axis in
                    let key = band.key(axis)
                    ScrubSlider(label: axis.title, value: Binding(
                        get: { session.params.hsl[key, default: 0] },
                        set: { session.params.hsl[key] = $0 == 0 ? nil : $0 }),
                        range: -100...100, zero: 0, snap: 1,
                        format: { String(format: "%+.0f", $0) },
                        disabled: !session.params.hslEnabled, resolution: 1)
                }
                .id(band)
            }
        }
        .disabled(session.digitalIntermediateActive)
    }
}
#endif
