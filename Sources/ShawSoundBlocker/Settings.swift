import Foundation
import Combine

/// Persisted user settings. Backed by UserDefaults so state survives relaunch.
final class Settings: ObservableObject {
    static let shared = Settings()

    private enum Key {
        static let autoMute = "autoMuteEnabled"
    }

    @Published var autoMuteEnabled: Bool {
        didSet { UserDefaults.standard.set(autoMuteEnabled, forKey: Key.autoMute) }
    }

    private init() {
        autoMuteEnabled = UserDefaults.standard.bool(forKey: Key.autoMute)
    }
}
