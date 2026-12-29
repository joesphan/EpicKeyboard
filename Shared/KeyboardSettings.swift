import Foundation
import CoreFoundation

enum SharedDefaults {
    /// Replace with the App Group configured for your signing team and bundle ID.
    static let appGroupID = "group.com.epickeyboard.app"

    static let store: UserDefaults = {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }()
}

enum KeyboardSettings {
    static let defaultBaseURL = "https://api.openai.com/v1"
    static let defaultAPIKey = ""

    static let baseURLKey = "apiBaseURL"
    static let apiKeyKey = "apiKey"
    static let predictionsEnabledKey = "predictionsEnabled"
    static let wordCompletionEnabledKey = "wordCompletionEnabled"
    static let autocorrectEnabledKey = "autocorrectEnabled"
    static let swipeEnabledKey = "swipeEnabled"
    static let hapticsEnabledKey = "hapticsEnabled"
    static let saveHistoryKey = "saveHistoryEnabled"
    static let historyKey = "savedHistory"
    static let protectedWordsKey = "protectedWords"
    static let suppressedSuggestionsKey = "suppressedSuggestions"
    static let asrLanguageKey = "asrLanguage"
    static let pinyinModeKey = "pinyinMode"
    static let readbackEnabledKey = "pinyinReadbackEnabled"
    static let languageChangedDarwinNotification = "com.epickeyboard.app.languageChanged"
    static let hostLanguageStampKey = "hostLanguageStamp"
    static let localChineseVariantKey = "keyboardChineseVariant"
    static let localChineseVariantStampKey = "keyboardChineseVariantStamp"

    static func postLanguageChangedNotification() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(rawValue: languageChangedDarwinNotification as CFString),
            nil,
            nil,
            true
        )
    }

    private static var store: UserDefaults { SharedDefaults.store }

    static func bool(_ key: String, default defaultValue: Bool) -> Bool {
        if store.object(forKey: key) == nil { return defaultValue }
        return store.bool(forKey: key)
    }

    /// Words the user explicitly kept (by undoing an autocorrection); never autocorrect them again.
    static var protectedWords: Set<String> {
        Set(store.stringArray(forKey: protectedWordsKey) ?? [])
    }

    static func protectWord(_ word: String) {
        let lower = word.lowercased()
        guard !lower.isEmpty else { return }
        var words = store.stringArray(forKey: protectedWordsKey) ?? []
        guard !words.contains(lower) else { return }
        words.append(lower)
        if words.count > 200 { words = Array(words.suffix(200)) }
        store.set(words, forKey: protectedWordsKey)
    }

    static func removeProtectedWord(_ word: String) {
        let lower = word.lowercased()
        var words = store.stringArray(forKey: protectedWordsKey) ?? []
        words.removeAll { $0 == lower }
        store.set(words, forKey: protectedWordsKey)
    }

    static var suppressedSuggestions: Set<String> {
        Set(store.stringArray(forKey: suppressedSuggestionsKey) ?? [])
    }

    static func isSuggestionSuppressed(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !lower.isEmpty && suppressedSuggestions.contains(lower)
    }

    /// Long-press a suggestion in the keyboard to forget it: drop it from the custom
    /// dictionary and saved prediction history, and hide it from future suggestions.
    static func forgetSuggestion(_ text: String) {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return }
        removeProtectedWord(lower)
        var items = store.stringArray(forKey: historyKey) ?? []
        items.removeAll { entry in
            if let arrow = entry.range(of: " → ") {
                let suggestion = String(entry[arrow.upperBound...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                return suggestion == lower
            }
            return entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lower
        }
        if items.isEmpty {
            store.removeObject(forKey: historyKey)
        } else {
            store.set(items, forKey: historyKey)
        }
        var suppressed = store.stringArray(forKey: suppressedSuggestionsKey) ?? []
        if !suppressed.contains(lower) { suppressed.append(lower) }
        if suppressed.count > 500 { suppressed = Array(suppressed.suffix(500)) }
        store.set(suppressed, forKey: suppressedSuggestionsKey)
    }

    static func restoreSuppressedSuggestion(_ text: String) {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var suppressed = store.stringArray(forKey: suppressedSuggestionsKey) ?? []
        suppressed.removeAll { $0 == lower }
        store.set(suppressed, forKey: suppressedSuggestionsKey)
    }

    static var asrLanguage: String {
        let value = (store.string(forKey: asrLanguageKey) ?? "auto").lowercased()
        return ["auto", "en", "zh", "yue"].contains(value) ? value : "auto"
    }

    /// Record a host-picker change so the extension does not keep an older keyboard-local choice.
    static func markHostLanguageChanged() {
        store.set(UUID().uuidString, forKey: hostLanguageStampKey)
    }

    static var selectedChineseVariant: String {
        let sharedStamp = store.string(forKey: hostLanguageStampKey) ?? ""
        let localStamp = UserDefaults.standard.string(forKey: localChineseVariantStampKey) ?? ""
        if sharedStamp == localStamp,
           let local = UserDefaults.standard.string(forKey: localChineseVariantKey) {
            return local == "yue" ? "yue" : "auto"
        }
        let sharedVariant = asrLanguage == "yue" ? "yue" : "auto"
        UserDefaults.standard.set(sharedVariant, forKey: localChineseVariantKey)
        UserDefaults.standard.set(sharedStamp, forKey: localChineseVariantStampKey)
        return sharedVariant
    }

    static func setSelectedChineseVariant(_ variant: String) {
        let normalized = variant == "yue" ? "yue" : "auto"
        let sharedStamp = store.string(forKey: hostLanguageStampKey) ?? ""
        UserDefaults.standard.set(normalized, forKey: localChineseVariantKey)
        UserDefaults.standard.set(sharedStamp, forKey: localChineseVariantStampKey)
        store.set(normalized, forKey: asrLanguageKey)
    }

    /// The extension cannot write the shared App Group without Full Access. Keep its live mode
    /// in the extension's own defaults so the toggle and dictation language survive a reload.
    static var pinyinMode: Bool {
        if UserDefaults.standard.object(forKey: pinyinModeKey) != nil {
            return UserDefaults.standard.bool(forKey: pinyinModeKey)
        }
        if store.object(forKey: pinyinModeKey) == nil { return false }
        return store.bool(forKey: pinyinModeKey)
    }

    static func setPinyinMode(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: pinyinModeKey)
        store.set(enabled, forKey: pinyinModeKey)
    }

    static var readbackEnabled: Bool {
        if store.object(forKey: readbackEnabledKey) == nil { return true }
        return store.bool(forKey: readbackEnabledKey)
    }

    /// iOS native dictation follows the custom keyboard's primaryLanguage. Apple Speech has no
    /// `yue-HK` recognizer: Hong Kong Cantonese is canonically `zh-HK` (Traditional output),
    /// while Mainland Cantonese is `yue-CN`. Mandarin stays on `zh-CN`.
    static func nativeDictationLanguage(forPinyinMode pinyinMode: Bool) -> String {
        guard pinyinMode else { return "en-US" }
        return selectedChineseVariant == "yue" ? "zh-HK" : "zh-CN"
    }

    static var predictionsEnabled: Bool { bool(predictionsEnabledKey, default: true) }
    static var wordCompletionEnabled: Bool { bool(wordCompletionEnabledKey, default: true) }
    static var autocorrectEnabled: Bool { bool(autocorrectEnabledKey, default: true) }
    static var swipeEnabled: Bool { bool(swipeEnabledKey, default: true) }
    static var hapticsEnabled: Bool { bool(hapticsEnabledKey, default: true) }

    /// Off by default: typing and predictions are never persisted unless explicitly enabled.
    static var saveHistoryEnabled: Bool {
        store.bool(forKey: saveHistoryKey)
    }

    static func normalizedBaseURL(_ raw: String? = nil) -> String {
        var value = (raw ?? store.string(forKey: baseURLKey) ?? defaultBaseURL)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { value = defaultBaseURL }
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }

    static func apiKey(_ raw: String? = nil) -> String {
        let value = (raw ?? store.string(forKey: apiKeyKey) ?? defaultAPIKey)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? defaultAPIKey : value
    }

    /// Only writes when the user explicitly turned on "Save prediction history".
    static func recordAcceptedPrediction(context: String, suggestion: String) {
        guard saveHistoryEnabled else { return }
        let trimmedContext = String(context.suffix(80)).trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = "\(trimmedContext) → \(suggestion)"
        var items = store.stringArray(forKey: historyKey) ?? []
        items.insert(entry, at: 0)
        if items.count > 100 { items = Array(items.prefix(100)) }
        store.set(items, forKey: historyKey)
    }
}
