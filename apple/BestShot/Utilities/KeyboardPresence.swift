import Observation
import SwiftUI
#if canImport(GameController)
import GameController
#endif

/// Whether a hardware keyboard is connected, live (App Kit GUIDE › Monitor mode:
/// key hints show only with a keyboard). The kit's own `KeyboardPresence` (kit 0.10)
/// in the shape BestShot's kit (0.9) can hold: GameController's `GCKeyboard.coalesced`
/// and its connect and disconnect notifications. A Mac always has one.
@MainActor
@Observable
final class KeyboardPresence {
    static let shared = KeyboardPresence()

    private(set) var isConnected: Bool

    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {
        #if os(macOS)
        isConnected = true
        #elseif canImport(GameController)
        isConnected = GCKeyboard.coalesced != nil
        for name in [Notification.Name.GCKeyboardDidConnect, .GCKeyboardDidDisconnect] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { KeyboardPresence.shared.update() }
            })
        }
        #else
        isConnected = false
        #endif
    }

    private func update() {
        #if canImport(GameController) && !os(macOS)
        let now = GCKeyboard.coalesced != nil
        if now != isConnected { isConnected = now }
        #endif
    }
}
