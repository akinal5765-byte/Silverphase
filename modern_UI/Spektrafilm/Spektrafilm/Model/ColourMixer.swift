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

enum GradeZone: String, CaseIterable, Identifiable {
    case shadows, midtones, highlights
    var id: Self { self }
    func key(_ axis: MixerAxis) -> String { "grade_\(rawValue)_\(axis.rawValue)" }
    var keys: [String] { MixerAxis.allCases.map(key) }
    var tintKeys: [String] { [key(.hue), key(.saturation)] }
    @MainActor var title: String {
        switch self {
        case .shadows: T("Shadows", "阴影", "陰影")
        case .midtones: T("Midtones", "中间调", "中間調")
        case .highlights: T("Highlights", "高光", "高光")
        }
    }
}

enum GradeControl {
    static let wheelKeys = GradeZone.allCases.flatMap(\.keys) + ["grade_balance", "grade_blending"]
    static let globalKeys = ["grade_vibrance", "grade_saturation"]
    static let allKeys = wheelKeys + globalKeys

    static func range(_ key: String) -> ClosedRange<Double> {
        if key.hasSuffix("_hue") { return 0...360 }
        if key.hasSuffix("_saturation"), key != "grade_saturation" { return 0...100 }
        return -100...100
    }

    static func cleaned(_ values: [String: Double], keys: [String]) -> [String: Double] {
        var result: [String: Double] = [:]
        for key in keys {
            if let v = values[key]?.clamped(to: range(key)), v != 0 { result[key] = v }
        }
        return result
    }

    @MainActor static var balance: String { T("Balance", "平衡", "平衡") }
    @MainActor static var blending: String { T("Blending", "混合", "混合") }
    @MainActor static var vibrance: String { T("Vibrance", "自然饱和度", "自然飽和度") }
}

enum GradeTool: String, CaseIterable, Identifiable {
    case hsl, wheels, global
    var id: Self { self }

    @MainActor var title: String {
        switch self {
        case .hsl: "HSL"
        case .wheels: T("Colour Wheels", "三向色轮", "三向色輪")
        case .global: T("Global Colour", "全局色彩", "全域色彩")
        }
    }
    @MainActor static var summary: String {
        T("Colour mixer, colour wheels and global colour.", "色彩混合器、三向色轮和全局色彩。", "色彩混合器、三向色輪和全域色彩。")
    }
}

struct GradePicker: View {
    @Binding var tool: GradeTool
    var body: some View {
        Picker("", selection: $tool) {
            ForEach(GradeTool.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden().padding(.vertical, 6)
        .accessibilityIdentifier("grading.tools")
    }
}

struct GradeWheel: View {
    @Binding var zone: GradeZone
    let value: (String) -> Double
    let update: (Double, Double) -> Void
    let interaction: (Bool) -> Void
    let reset: () -> Void
    let resetTint: () -> Void
    @State private var grabPoint: CGPoint?
    @GestureState private var dragging = false
    private let radius: CGFloat = 76
#if os(macOS)
    // Do not take clicks away from the Mac disc outside the visible handle.
    private let handleTarget: CGFloat = 16
#else
    private let handleTarget: CGFloat = 44
#endif

    // OKLab hue angles of the sRGB primaries and secondaries, in screen order.
    private static let stops: [Gradient.Stop] = [
        .init(color: Color(red: 1, green: 0, blue: 0.55), location: 0),
        .init(color: .red, location: 29/360), .init(color: .yellow, location: 110/360),
        .init(color: .green, location: 142/360), .init(color: .cyan, location: 195/360),
        .init(color: .blue, location: 264/360), .init(color: Color(red: 1, green: 0, blue: 1), location: 328/360),
        .init(color: Color(red: 1, green: 0, blue: 0.55), location: 1)
    ]

    static func coordinates(_ point: CGPoint, radius: CGFloat, previousHue: Double) -> (Double, Double) {
        let x = point.x - radius, y = point.y - radius
        let saturation = min(100, (100 * hypot(x, y) / radius).rounded())
        let degrees = (atan2(y, x) * 180 / .pi).rounded()
        return (saturation == 0 ? previousHue : (degrees < 0 ? degrees + 360 : degrees), saturation)
    }

    var body: some View {
        let hue = value(zone.key(.hue))
        let amount = value(zone.key(.saturation))
        let angle = hue * .pi / 180
        VStack(spacing: 8) {
            Picker("", selection: $zone) {
                ForEach(GradeZone.allCases) { item in
                    Text(item.title + (item.keys.contains { value($0) != 0 } ? " •" : "")).tag(item)
                }
            }
            .pickerStyle(.segmented).labelsHidden()
            Circle()
                .fill(AngularGradient(stops: Self.stops, center: .center))
                .overlay(Circle().fill(RadialGradient(colors: [.gray, .gray.opacity(0)], center: .center,
                                                       startRadius: 0, endRadius: radius)))
                .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 0.5).scaleEffect(0.5))
                .frame(width: 2 * radius, height: 2 * radius)
                .contentShape(Circle())
                .gesture(DragGesture(minimumDistance: 0)
                    .updating($dragging) { _, state, _ in state = true }
                    .onChanged { event in
                        interaction(true)
                        let pair = Self.coordinates(event.location, radius: radius, previousHue: hue)
                        update(pair.0, pair.1)
                    }
                    .onEnded { _ in interaction(false) })
                .accessibilityHidden(true)
                .overlay {
                    // Only the handle owns the double click. Touch-down in its
                    // touch target must not move it before the second tap.
                    let dx = radius * cos(angle) * amount / 100
                    let dy = radius * sin(angle) * amount / 100
                    Circle().stroke(.black.opacity(0.75), lineWidth: 4)
                        .overlay(Circle().stroke(.white, lineWidth: 2))
                        .frame(width: 13, height: 13)
                        .frame(width: handleTarget, height: handleTarget).contentShape(Circle())
                        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("grading.disc"))
                            .updating($dragging) { _, active, _ in active = true }
                            .onChanged { event in
                                if grabPoint == nil {
                                    grabPoint = CGPoint(x: radius + dx, y: radius + dy)
                                    interaction(true)
                                }
#if os(macOS)
                                let point = event.location // retain absolute pointer placement
#else
                                guard let origin = grabPoint else { return }
                                let point = CGPoint(x: origin.x + event.translation.width,
                                                    y: origin.y + event.translation.height)
#endif
                                let pair = Self.coordinates(point, radius: radius, previousHue: hue)
                                update(pair.0, pair.1)
                            }
                            .onEnded { _ in grabPoint = nil; interaction(false) })
                        .simultaneousGesture(TapGesture(count: 2).onEnded {
                            if amount != 0 || hue != 0 { resetTint() }
                        })
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(zone.title + " · " + T("Reset tint", "色轮归零", "色輪歸零"))
                        .accessibilityValue(String(format: "%.0f° · %.0f%%", hue, amount))
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { if amount != 0 || hue != 0 { resetTint() } }
                        .accessibilityIdentifier("grading.knob." + zone.rawValue)
                        .offset(x: dx, y: dy)
                }
                .coordinateSpace(name: "grading.disc")
                .onChange(of: dragging) { _, active in
                    if !active { grabPoint = nil; interaction(false) }
                }
                .onDisappear { if dragging { grabPoint = nil; interaction(false) } }
                .padding(.vertical, 6)
            HStack {
                Text(String(format: "%.0f°  ·  %.0f%%", hue, amount)).monospacedDigit()
                Spacer()
                Button(T("Reset Range", "重置此影调", "重置此影調"), action: reset)
                    .buttonStyle(.plain).disabled(!zone.keys.contains { value($0) != 0 })
            }.font(.callout).foregroundStyle(.secondary)
        }
    }
}

#if os(macOS)
extension FilmParams {
    func resettingWheelTint(_ zone: GradeZone) -> Self {
        var copy = self
        for key in zone.tintKeys { copy.wheels[key] = nil }
        return copy
    }
}

struct GradingSection: View {
    @Bindable var session: Session
    @State private var tool = GradeTool.hsl
    @State private var zone = GradeZone.shadows

    private var global: Bool { tool == .global }
    private var enabled: Bool { global ? session.params.globalColourEnabled : session.params.wheelsEnabled }

    var body: some View {
        GradePicker(tool: $tool)
        if tool == .hsl {
            ColourMixerSection(session: session)
        } else {
            PanelSection(tool.title, key: tool.rawValue, blockTitle: tool.title, menu: { AnyView(
                Button(T("Reset", "重置", "重置")) {
                    var p = session.params
                    if global { p.globalColour = [:]; p.globalColourEnabled = true }
                    else { p.wheels = [:]; p.wheelsEnabled = true }
                    session.params = p
                }
            ) }) {
                RailRows {
                    ToggleRow(label: tool.title, isOn: global ? $session.params.globalColourEnabled : $session.params.wheelsEnabled)
                    if global {
                        slider(GradeControl.vibrance, "grade_vibrance")
                        slider(MixerAxis.saturation.title, "grade_saturation")
                    } else {
                        GradeWheel(zone: $zone, value: { session.params.wheels[$0, default: 0] }, update: { hue, amount in
                            var p = session.params
                            p.wheels[zone.key(.hue)] = hue == 0 ? nil : hue
                            p.wheels[zone.key(.saturation)] = amount == 0 ? nil : amount
                            session.params = p
                        }, interaction: session.parameterInteraction, reset: {
                            var p = session.params
                            for key in zone.keys { p.wheels[key] = nil }
                            session.params = p
                        }, resetTint: {
                            session.params = session.params.resettingWheelTint(zone)
                        }).disabled(!enabled)
                        ForEach(MixerAxis.allCases) { axis in slider(axis.title, zone.key(axis)) }.id(zone)
                        slider(GradeControl.balance, "grade_balance")
                        slider(GradeControl.blending, "grade_blending")
                    }
                }
            }
            .id(tool)
            .disabled(session.digitalIntermediateActive)
        }
    }

    private func slider(_ label: String, _ key: String) -> some View {
        let path = global ? \FilmParams.globalColour : \FilmParams.wheels
        return ScrubSlider(label: label, value: Binding(
            get: { session.params[keyPath: path][key, default: 0] },
            set: { session.params[keyPath: path][key] = $0 == 0 ? nil : $0 }),
            range: GradeControl.range(key), zero: 0, snap: ToolRulerScale.step(in: GradeControl.range(key)),
            format: { String(format: key.hasSuffix("_hue") ? "%.0f°" : "%.0f", $0) },
            disabled: !enabled, resolution: 1)
    }
}
#endif
