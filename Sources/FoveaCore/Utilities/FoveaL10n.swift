import Foundation

public enum FoveaLanguage: String, CaseIterable, Codable, Equatable, Sendable {
    case system
    case zhHans = "zh-Hans"
    case en = "en"
    case zhHant = "zh-Hant"

    public static let supportedLocaleCodes: [String] = ["zh-Hans", "en", "zh-Hant"]

    public var localeCode: String? {
        switch self {
        case .system: return nil
        case .zhHans, .en, .zhHant: return rawValue
        }
    }

    public var displayName: String {
        switch self {
        case .system: return FoveaL10n.tr("settings.language.system", default: "跟随系统")
        case .zhHans: return "简体中文"
        case .en: return "English"
        case .zhHant: return "繁體中文"
        }
    }

    public static func from(overrideCode: String?) -> FoveaLanguage {
        guard let code = overrideCode, let match = FoveaLanguage(rawValue: code) else {
            return .system
        }
        return match
    }
}

/// Lightweight localization loader supporting `.lproj/Localizable.strings` compiled from `Localizable.xcstrings`.
public enum FoveaL10n {
    private static let preferredLanguageKey = "fovea.preferredLanguage"

    public static func resolveLanguageCode(
        preferredOverride: String?,
        systemLanguages: [String] = Locale.preferredLanguages,
        availableLocalizations: [String] = FoveaLanguage.supportedLocaleCodes
    ) -> String {
        let availableSet = Set(availableLocalizations)
        if let preferredOverride, availableSet.contains(preferredOverride) {
            return preferredOverride
        }

        for raw in systemLanguages {
            let lower = raw.lowercased()
            if availableSet.contains(raw) {
                return raw
            }
            if lower.hasPrefix("zh-hant") || lower.hasPrefix("zh-tw") || lower.hasPrefix("zh-hk") || lower.hasPrefix("zh-mo") {
                if availableSet.contains("zh-Hant") { return "zh-Hant" }
            }
            if lower.hasPrefix("zh") {
                if availableSet.contains("zh-Hans") { return "zh-Hans" }
            }
            if lower.hasPrefix("en") {
                if availableSet.contains("en") { return "en" }
            }
        }
        return availableSet.contains("zh-Hans") ? "zh-Hans" : (availableLocalizations.first ?? "zh-Hans")
    }

    public static func localizedBundle(
        in baseBundle: Bundle = .main,
        languageOverride: String? = nil,
        defaults: UserDefaults = .standard
    ) -> Bundle {
        let overrideCode = languageOverride ?? defaults.string(forKey: preferredLanguageKey)
        let resolved = resolveLanguageCode(
            preferredOverride: overrideCode,
            availableLocalizations: FoveaLanguage.supportedLocaleCodes
        )
        if let path = baseBundle.path(forResource: resolved, ofType: "lproj"),
           let subBundle = Bundle(path: path) {
            return subBundle
        }
        return baseBundle
    }

    public static func tr(
        _ key: String,
        default defaultValue: String? = nil,
        bundle: Bundle = .main,
        languageOverride: String? = nil
    ) -> String {
        let fallback = defaultValue ?? key
        let targetBundle = localizedBundle(in: bundle, languageOverride: languageOverride)
        let sentinel = "__FOVEA_L10N_MISSING__"
        let localized = targetBundle.localizedString(forKey: key, value: sentinel, table: "Localizable")
        if localized != sentinel {
            return localized
        }
        return fallback
    }

    public static func trFormat(
        _ key: String,
        default defaultValue: String? = nil,
        bundle: Bundle = .main,
        languageOverride: String? = nil,
        _ args: CVarArg...
    ) -> String {
        let template = tr(key, default: defaultValue, bundle: bundle, languageOverride: languageOverride)
        return String(format: template, locale: Locale.current, arguments: args)
    }
}
