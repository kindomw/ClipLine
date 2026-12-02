import Combine
import Foundation
import os

enum AppLanguage: String, CaseIterable, Identifiable {
    case system = ""
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case en = "en"
    case ja = "ja"
    case ko = "ko"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return L("System Default")
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .en: return "English"
        case .ja: return "日本語"
        case .ko: return "한국어"
        }
    }
}

final class AppLocalization: ObservableObject, @unchecked Sendable {
    static let shared = AppLocalization()
    static let didChangeNotification = Notification.Name("local.clipline.languageDidChange")
    private static let selectedKey = "selectedLanguage"

    @Published private(set) var revision = 0

    private let lock = OSAllocatedUnfairLock<Bundle>(initialState: AppLocalization.resolveBundle(for: AppLocalization.savedLanguage()))

    var current: AppLanguage {
        get { Self.savedLanguage() }
        set {
            let defaults = UserDefaults.standard
            if newValue == .system {
                defaults.removeObject(forKey: Self.selectedKey)
                defaults.removeObject(forKey: "AppleLanguages")
            } else {
                defaults.set(newValue.rawValue, forKey: Self.selectedKey)
                defaults.set([newValue.rawValue], forKey: "AppleLanguages")
            }
            let nextBundle = Self.resolveBundle(for: newValue)
            lock.withLock { $0 = nextBundle }
            DispatchQueue.main.async { [weak self] in
                self?.revision += 1
                NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
            }
        }
    }

    var bundle: Bundle {
        lock.withLock { $0 }
    }

    private static func savedLanguage() -> AppLanguage {
        let raw = UserDefaults.standard.string(forKey: selectedKey) ?? ""
        return AppLanguage(rawValue: raw) ?? .system
    }

    private static func resolveBundle(for language: AppLanguage) -> Bundle {
        guard language != .system,
              let path = Bundle.main.path(forResource: language.rawValue, ofType: "lproj"),
              let localized = Bundle(path: path) else {
            return .main
        }
        return localized
    }
}

/// Looks up text in the active `.lproj/Localizable.strings`, keyed by the
/// English text itself. Falls back to English when a key is missing.
func L(_ english: String) -> String {
    AppLocalization.shared.bundle.localizedString(forKey: english, value: nil, table: nil)
}
