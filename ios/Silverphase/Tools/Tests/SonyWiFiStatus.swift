import Foundation

@main struct SonyWiFiStatusTests {
    static func main() {
        for (value, state): (UInt8, MobileSonyWiFiState) in [(0, .off), (1, .starting), (2, .ready), (3, .stopping)] {
            let result = MobileSonyWiFiState.parse(Data([4, 0, 1, value, 0]))
            precondition(result?.state == state && result?.reason == 0)
        }
        let later = MobileSonyWiFiState.parse(Data([2, 0, 99, 4, 0, 1, 0, 4]))
        precondition(later?.state == .off && later?.reason == 4)
        for malformed: [UInt8] in [[], [4,0,1,2], [1,2], [4,0,1,4,0], [2,0,1], [2,0,9]] {
            precondition(MobileSonyWiFiState.parse(Data(malformed)) == nil)
        }
        print("11 Sony Wi-Fi state fixtures passed (ready, starting, stopping, reason and malformed).")
    }
}
