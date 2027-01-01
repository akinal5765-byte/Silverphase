// swiftc ParamValue.swift MobileRAWPreview.swift MobileRAWPreviewChecks.swift -o <test>
import Foundation

@main enum MobileRAWPreviewChecks {
    static func main() {
        let url = URL(fileURLWithPath: "/library/frame.arw")
        let recipe: [String: ParamValue] = [MobileRAWInput.versionKey: .string("9"),
                                          "_temperature": .double(5600), "_tint": .double(0)]
        func input(_ changes: [String: ParamValue] = [:], source: URL? = nil) -> MobileRAWInput {
            let updated = recipe.merging(changes) { _, value in value }
            return MobileRAWInput(url: source ?? url, recipe: updated,
                                  knownVersion: updated[MobileRAWInput.versionKey]?.stringValue)!
        }
        func live(_ input: MobileRAWInput, _ mp: Double = 0.8, native: Double = 24,
                  free: Double = 4e9, low: Bool = false, dng: Bool = false) -> MobileRAWInput.LiveKey? {
            input.liveKey(megapixels: mp, nativeMP: native, availableBytes: free, lowPower: low, isDNG: dng)
        }

        let frame = input()
        let raw8 = input([MobileRAWInput.versionKey: .string("8")])
        let other = input(source: url.deletingLastPathComponent().appendingPathComponent("copy.arw"))
        precondition(MobileRAWInput(url: url, recipe: recipe, knownVersion: nil) == nil)
        precondition(MobileRAWInput(url: url, recipe: recipe, knownVersion: "8") == nil)
        precondition(live(frame) != nil && live(raw8) != nil && live(raw8) != live(frame))
        precondition(input(["film_stock": .string("other"), "camera_prep_exposure_ev": .double(1)]) == frame)
        for item in [other, raw8, input([MobileRAWInput.sharpeningKey: .bool(true)]),
                     input([MobileRAWInput.contrastKey: .bool(true)]), input(["_lens": .bool(true)])] {
            precondition(item != frame && live(item) != live(frame))
        }
        for edit in [["_temperature": ParamValue.double(5700)], ["_tint": .double(5)]] {
            let changed = input(edit)
            precondition(frame != changed && live(frame) == live(changed))
            let updated = recipe.merging(edit) { _, value in value }
            precondition(MobileRAWInput.matchStamp("v", recipe: recipe) != MobileRAWInput.matchStamp("v", recipe: updated))
        }
        let partial = recipe.filter { $0.key != "_tint" }
        precondition(live(MobileRAWInput(url: url, recipe: partial, knownVersion: "9")!) != live(frame))
        precondition(MobileRAWInput.matchStamp("v", recipe: partial) != MobileRAWInput.matchStamp("v", recipe: recipe))
        precondition(MobileRAWInput.matchStamp("v", recipe: [:]) == "v")
        precondition(MobileRAWInput.matchStamp("v", recipe: ["_lens": .bool(true)]) != "v")
        precondition(live(input([MobileRAWInput.versionKey: .string("9.dng")])) == nil)
        precondition(live(input(source: url.appendingPathExtension("DNG"))) == nil && live(frame, dng: true) == nil)
        precondition(live(frame, free: 0) == nil && live(frame, free: 2.28e9) == nil)
        precondition(live(frame, low: true) == nil && live(frame, 3.01) == nil)
        precondition(live(frame, native: 0.1) == nil && live(frame, native: 60, free: 1e10) == nil)
        precondition(live(frame, 1) != live(frame))
        precondition(MobileRAWInput.interactionEdge(3840, lowPower: true) == 800)
        precondition(MobileRAWInput.interactionEdge(1920, lowPower: false) == 1080)
        precondition(MobileRAWInput.interactionEdge(900, lowPower: false) == 900)
        print("Mobile RAW preview identity, WB, fallback, memory and power checks passed")
    }
}
