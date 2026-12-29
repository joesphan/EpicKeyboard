import SwiftUI
import UIKit

struct ContentView: View {
    @AppStorage(KeyboardSettings.baseURLKey, store: SharedDefaults.store)
    private var baseURL = KeyboardSettings.defaultBaseURL
    @AppStorage(KeyboardSettings.apiKeyKey, store: SharedDefaults.store)
    private var apiKey = KeyboardSettings.defaultAPIKey
    @AppStorage(KeyboardSettings.predictionsEnabledKey, store: SharedDefaults.store)
    private var predictionsEnabled = true
    @AppStorage(KeyboardSettings.wordCompletionEnabledKey, store: SharedDefaults.store)
    private var wordCompletionEnabled = true
    @AppStorage(KeyboardSettings.autocorrectEnabledKey, store: SharedDefaults.store)
    private var autocorrectEnabled = true
    @AppStorage(KeyboardSettings.swipeEnabledKey, store: SharedDefaults.store)
    private var swipeEnabled = true
    @AppStorage(KeyboardSettings.hapticsEnabledKey, store: SharedDefaults.store)
    private var hapticsEnabled = true
    @AppStorage(KeyboardSettings.saveHistoryKey, store: SharedDefaults.store)
    private var saveHistoryEnabled = false
    @AppStorage(KeyboardSettings.asrLanguageKey, store: SharedDefaults.store)
    private var asrLanguage = "auto"
    @AppStorage(KeyboardSettings.readbackEnabledKey, store: SharedDefaults.store)
    private var readbackEnabled = true

    @State private var testText = ""
    @State private var connectionStatus = ""
    @State private var testing = false
    @State private var history: [String] = []
    @State private var newWord = ""
    @State private var customWords: [String] = []
    @State private var forgottenSuggestions: [String] = []

    var body: some View {
        NavigationStack {
            Form {
                setupSection
                tryItSection
                aiServerSection
                featuresSection
                dictionarySection
                privacySection
            }
            .navigationTitle("Epic Keyboard")
            .onAppear {
                reloadHistory()
                reloadCustomWords()
                reloadForgottenSuggestions()
                if asrLanguage != "auto" && asrLanguage != "yue" { asrLanguage = "auto" }
            }
            .onChange(of: saveHistoryEnabled) { _, enabled in
                if enabled { reloadHistory() }
            }
            .onChange(of: asrLanguage) { _, _ in
                KeyboardSettings.markHostLanguageChanged()
                KeyboardSettings.postLanguageChangedNotification()
            }
        }
    }

    // MARK: - Sections

    private var setupSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                stepRow("1", "Settings → General → Keyboard → Keyboards → Add New Keyboard → Epic Keyboard.")
                stepRow("2", "Tap Epic Keyboard and turn on Allow Full Access (required for AI predictions).")
                stepRow("3", "In any app, switch keyboards with the globe key.")
            }
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                Label("Open Settings", systemImage: "gear")
            }
        } header: {
            Text("Setup")
        } footer: {
            Text("Predictions call your local AI server over Wi-Fi or WAN.")
        }
    }

    private var tryItSection: some View {
        Section("Try it") {
            TextEditor(text: $testText)
                .frame(minHeight: 120)
                .font(.body)
                .keyboardType(ProcessInfo.processInfo.arguments.contains("-urlKeyboardTest") ? .URL : .default)
            Text("Switch to Epic Keyboard with the globe key, then type here.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var aiServerSection: some View {
        Section {
            TextField("Base URL", text: $baseURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            SecureField("API key", text: $apiKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Picker("Chinese dictation language", selection: $asrLanguage) {
                Text("Mandarin (zh-CN)").tag("auto")
                Text("Cantonese (Hong Kong, zh-HK)").tag("yue")
            }
            Button {
                testConnection()
            } label: {
                if testing {
                    ProgressView()
                } else {
                    Label("Test connection", systemImage: "bolt.horizontal")
                }
            }
            .disabled(testing)
            if !connectionStatus.isEmpty {
                Text(connectionStatus)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("AI server and native dictation")
        } footer: {
            Text("Epic Keyboard is declared multilingual; its EN / 中 / 粵 buttons switch native iOS dictation at runtime between en-US, zh-CN, and zh-HK. Apple does not expose a yue-HK recognizer locale. Prediction, lookback, and autocorrect run on-device.")
        }
    }

    private var featuresSection: some View {
        Section("Features") {
            Toggle("Next-word lookback", isOn: $predictionsEnabled)
            Toggle("Word completion", isOn: $wordCompletionEnabled)
            Toggle("Autocorrect", isOn: $autocorrectEnabled)
            Toggle("Swipe typing", isOn: $swipeEnabled)
            Toggle("Haptic feedback on keypress", isOn: $hapticsEnabled)
            Toggle("Read back selected Chinese characters", isOn: $readbackEnabled)
        }
    }

    private var dictionarySection: some View {
        Section {
            HStack {
                TextField("Add a word", text: $newWord)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Add") { addWord() }
                    .disabled(newWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if customWords.isEmpty {
                Text("No custom words yet.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(customWords, id: \.self) { word in
                    HStack {
                        Text(word)
                        Spacer()
                        Button(role: .destructive) {
                            KeyboardSettings.removeProtectedWord(word)
                            reloadCustomWords()
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                    }
                }
            }
            if !forgottenSuggestions.isEmpty {
                Text("Forgotten suggestions")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                ForEach(forgottenSuggestions, id: \.self) { word in
                    HStack {
                        Text(word)
                        Spacer()
                        Button {
                            KeyboardSettings.restoreSuppressedSuggestion(word)
                            reloadForgottenSuggestions()
                        } label: {
                            Image(systemName: "arrow.uturn.backward.circle")
                        }
                        .accessibilityLabel("Restore \(word)")
                    }
                }
            }
        } header: {
            Text("Dictionary")
        } footer: {
            Text("Custom words are suggested as you type and never autocorrected. You can also tap the typed word in the keyboard bar to save it. Press and hold a suggestion in the keyboard to forget it.")
        }
    }

    private var privacySection: some View {
        Section {
            Toggle("Save prediction history", isOn: $saveHistoryEnabled)
            if saveHistoryEnabled {
                if history.isEmpty {
                    Text("No saved predictions.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(history.enumerated()), id: \.offset) { _, entry in
                        Text(entry)
                            .font(.footnote)
                    }
                    Button("Clear history", role: .destructive) {
                        SharedDefaults.store.removeObject(forKey: KeyboardSettings.historyKey)
                        reloadHistory()
                    }
                }
            }
        } header: {
            Text("Privacy")
        } footer: {
            Text("Off by default: typing and next-word lookback stay in memory on this device and are never sent to a server. Turn this on to explicitly save tapped suggestions locally.")
        }
    }

    // MARK: - Actions

    private func stepRow(_ number: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(number)
                .font(.caption.bold())
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.accentColor.opacity(0.18)))
            Text(text)
                .font(.subheadline)
        }
    }

    private func testConnection() {
        testing = true
        connectionStatus = ""
        let key = apiKey
        let base = baseURL
        Task { @MainActor in
            do {
                let models = try await AIAPI.testConnection(baseURL: base, apiKey: key)
                let modelLine = models.isEmpty ? "connected" : models
                connectionStatus = "Connected — \(modelLine)"
            } catch {
                connectionStatus = "Failed: \(error.localizedDescription)"
            }
            testing = false
        }
    }

    private func addWord() {
        let word = newWord.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !word.isEmpty else { return }
        KeyboardSettings.protectWord(word)
        newWord = ""
        reloadCustomWords()
    }

    private func reloadCustomWords() {
        customWords = Array(KeyboardSettings.protectedWords).sorted()
    }

    private func reloadForgottenSuggestions() {
        forgottenSuggestions = KeyboardSettings.suppressedSuggestions.sorted()
    }

    private func reloadHistory() {
        history = SharedDefaults.store.stringArray(forKey: KeyboardSettings.historyKey) ?? []
    }
}
