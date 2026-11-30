import Foundation
import Testing
@testable import FinderAlt

struct AppUpdaterTests {
    @Test func acceptsOnlyBase64Ed25519PublicKeys() {
        #expect(AppUpdater.hasPublicKey(Data(repeating: 7, count: 32).base64EncodedString()))
        #expect(!AppUpdater.hasPublicKey("SPARKLE_PUBLIC_ED_KEY_PLACEHOLDER"))
        #expect(!AppUpdater.hasPublicKey(Data(repeating: 7, count: 16).base64EncodedString()))
        #expect(!AppUpdater.hasPublicKey(nil))
    }
}
