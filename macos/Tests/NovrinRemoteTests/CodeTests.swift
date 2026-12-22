import CoreImage
import Testing
@testable import NovrinRemote

struct CodeTests {
    @MainActor @Test func theCodePictureCanBeRead() throws {
        let link = "novrinremote://pair?h=192.168.1.10&p=8687&f=\(String(repeating: "a", count: 64))&c=7K3QMX9T2B"
        let small = CIImage(cgImage: try #require(ThisComputerPage.qr(link))), big = small.samplingNearest().transformed(by: .init(scaleX: 6, y: 6))
        let found = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil)!.features(in: big)
        #expect(found.compactMap { ($0 as? CIQRCodeFeature)?.messageString } == [link])
    }
}
