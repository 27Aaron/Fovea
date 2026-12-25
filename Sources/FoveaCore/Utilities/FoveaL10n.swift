import Foundation

public enum FoveaLanguage: String, CaseIterable, Codable, Equatable, Sendable {
    case system
    case de = "de"
    case en = "en"
    case es = "es"
    case fr = "fr"
    case it = "it"
    case ja = "ja"
    case ko = "ko"
    case ptBR = "pt-BR"
    case ru = "ru"
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"

    public static let supportedLocaleCodes: [String] = [
        "de", "en", "es", "fr", "it", "ja", "ko", "pt-BR", "ru", "zh-Hans", "zh-Hant"
    ]

    public var localeCode: String? {
        switch self {
        case .system: return nil
        default: return rawValue
        }
    }

    public var displayName: String {
        switch self {
        case .system: return FoveaL10n.tr("settings.language.system", default: "跟随系统")
        case .de: return "Deutsch"
        case .en: return "English"
        case .es: return "Español"
        case .fr: return "Français"
        case .it: return "Italiano"
        case .ja: return "日本語"
        case .ko: return "한국어"
        case .ptBR: return "Português (Brasil)"
        case .ru: return "Русский"
        case .zhHans: return "简体中文"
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

        let lowerToCanonical = Dictionary(
            availableLocalizations.map { ($0.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )

        for raw in systemLanguages {
            let normalized = raw.replacingOccurrences(of: "_", with: "-")
            let lower = normalized.lowercased()
            if let exact = lowerToCanonical[lower] {
                return exact
            }
            if lower.hasPrefix("zh-hant") || lower.hasPrefix("zh-tw") || lower.hasPrefix("zh-hk") || lower.hasPrefix("zh-mo") {
                if let match = lowerToCanonical["zh-hant"] { return match }
            }
            if lower.hasPrefix("zh") {
                if let match = lowerToCanonical["zh-hans"] { return match }
            }
            if lower.hasPrefix("pt") {
                if let match = lowerToCanonical["pt-br"] { return match }
            }
            let primarySubtag = lower.split(separator: "-").first.map(String.init) ?? lower
            if let match = lowerToCanonical[primarySubtag] {
                return match
            }
        }
        if let english = lowerToCanonical["en"] {
            return english
        }
        return availableLocalizations.first ?? "en"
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
        return String(format: template, locale: nil, arguments: args)
    }
}
