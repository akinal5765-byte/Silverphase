import SwiftUI

struct RulerParameterRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let defaultValue: Double
    var fractionDigits = 2
    var entryRange: ClosedRange<Double>? = nil
    var step: Double? = nil
    var scalesToWidth = false
    var referenceValue: Double? = nil
    var onInteraction: ((Bool) -> Void)? = nil
    var identifier: String? = nil
    var bottomSpacing: CGFloat = 8
    let onReset: () -> Void
    @State private var preview: Double?
    @State private var entering = false
    @State private var entry = ""
    private var shown: Double { preview ?? value }
    private var resolution: Double { pow(10, -Double(fractionDigits)) }
    var body: some View {
        let label = String(format: "%.*f", fractionDigits, shown)
        VStack(spacing: 0) {
            HStack(alignment: .center) {
                Text(title).font(EditorDesign.parameter).foregroundStyle(MobileStyle.secondaryText)
                    .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    onInteraction?(false)
                    entry = String(format: "%.*f", fractionDigits, value); entering = true
                } label: {
                    Text(label)
                        .font(EditorDesign.numericValue)
                        .modifier(AdjustmentNumberTransition(value: shown, fractionDigits: fractionDigits))
                        .transaction { transaction in
                            // Avoid restarting the rolling digit animation on every pan.
                            if preview != nil {
                                transaction.animation = nil
                                transaction.disablesAnimations = true
                            }
                        }
                        .foregroundStyle(.primary)
                        .frame(minWidth: EditorDesign.hitSize, minHeight: EditorDesign.hitSize, alignment: .trailing)
                }.buttonStyle(.plain).accessibilityLabel(T("Enter ", "输入", "輸入") + title)
            }.frame(minHeight: EditorDesign.hitSize)
            ToolTickRuler(value: $value, range: range, keyMarks: [], anchor: defaultValue,
                          height: EditorDesign.hitSize, step: step, scalesToWidth: scalesToWidth, resolution: resolution, referenceValue: referenceValue,
                          commitsWhileDragging: onInteraction != nil, onPreview: { preview = $0 },
                          onDragging: { onInteraction?($0) }, onEnd: { preview = nil },
                          onReset: onReset)
                .frame(maxWidth: .infinity, minHeight: EditorDesign.hitSize, maxHeight: EditorDesign.hitSize)
                .clipped()
                .accessibilityElement().accessibilityLabel(title)
                .accessibilityIdentifier(identifier ?? "ruler." + title)
                .accessibilityValue(label)
                .accessibilityHint(T("Double-tap the ruler to restore the default", "双击刻度尺恢复默认值", "按兩下刻度尺恢復預設值"))
                .accessibilityAction(named: T("Restore the default", "恢复默认值", "恢復預設值")) { preview = nil; onReset() }
                .accessibilityAdjustableAction { direction in
                    value = ToolRulerScale.advanced(value, forward: direction == .increment, range: range, resolution: resolution)
                }
        }
        .padding(.bottom, bottomSpacing).frame(maxWidth: .infinity, alignment: .leading)
        .alert(T("Enter ", "输入", "輸入") + title, isPresented: $entering) {
            TextField(title, text: $entry).keyboardType(.numbersAndPunctuation)
            Button(T("Cancel", "取消", "取消"), role: .cancel) { entering = false }
            Button(T("OK", "确定", "確定")) {
                entering = false
                onInteraction?(false)
                let localized = entry.replacingOccurrences(of: ",", with: ".")
                if let number = Double(localized), number.isFinite { let bounds = entryRange ?? range; value = min(bounds.upperBound, max(bounds.lowerBound, number)) }
            }
        } message: { Text(String(format: T("Range %g to %g", "范围 %g 至 %g", "範圍 %g 至 %g"), (entryRange ?? range).lowerBound, (entryRange ?? range).upperBound)) }
    }
}


// Shared checkmark row for editor and camera recipes.
struct ParameterFlagRow: View {
    let title: String
    @Binding var value: Bool
    var body: some View {
        Button { value.toggle() } label: {
            HStack {
                Text(title).font(EditorDesign.parameter).foregroundStyle(MobileStyle.secondaryText)
                Spacer()
                ZStack {
                    RoundedRectangle(cornerRadius: 3).strokeBorder(value ? MobileStyle.accent : .white.opacity(0.3), lineWidth: 1)
                    if value { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(MobileStyle.accent) }
                }.frame(width: 14, height: 14)
            }.frame(height: MobileStyle.row).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(title)
            .accessibilityValue(value ? T("On", "已开启", "已開啟") : T("Off", "已关闭", "已關閉"))
    }
}
