import SwiftUI

struct SettingsView: View {
    @Environment(Coach.self) private var coach

    var body: some View {
        #if os(macOS)
        TabView {
            ProviderSettingsView()
                .tabItem { Label("AI Provider", systemImage: "sparkles") }
            AboutSettingsView()
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 560, height: 560)
        #else
        // The iPhone Settings tab: one form, with About and the Korean check
        // pushed from it (see `ContentView`).
        ProviderSettingsView()
            .navigationTitle("Settings")
        #endif
    }
}

private struct ProviderSettingsView: View {
    @Environment(Coach.self) private var coach
    @State private var keyInput: String = ""
    @State private var saved = false
    @State private var signingIn: Task<Void, Never>?
    @State private var signInError: String?
    @AppStorage(DeveloperMode.key) private var developerMode = false
    @Environment(\.openURL) private var openURL
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some View {
        @Bindable var coach = coach
        Form {
            Section {
                Picker("Provider", selection: Binding(
                    get: { coach.providerKind },
                    set: { newValue in
                        coach.switchProvider(to: newValue)
                        keyInput = coach.key(for: newValue)
                        saved = false
                        signInError = nil
                    }
                )) {
                    ForEach(LLMProviderKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }

                if coach.providerKind != .apple {
                    Picker("Chat model", selection: $coach.model) {
                        ForEach(coach.providerKind.suggestedModels, id: \.self) { m in
                            Text(m).tag(m)
                        }
                        if !coach.providerKind.suggestedModels.contains(coach.model) {
                            Text(coach.model).tag(coach.model)
                        }
                    }

                    Picker("Quick-tasks model", selection: $coach.quickModel) {
                        ForEach(coach.providerKind.suggestedModels, id: \.self) { m in
                            Text(m).tag(m)
                        }
                        if !coach.providerKind.suggestedModels.contains(coach.quickModel) {
                            Text(coach.quickModel).tag(coach.quickModel)
                        }
                    }
                }
            } header: {
                Text("Coaching engine")
            } footer: {
                Text(footerText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if coach.providerKind == .apple {
                appleStatusSection
            } else {
                keySection
            }

            #if os(macOS)
            Section {
                // Developer tools stay hidden unless developer mode is on (⌃⌥⌘D).
                if developerMode {
                    HStack {
                        Text("See how well the current model handles Korean study tasks.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Run Korean check…") { openWindow(id: KoreanEvalView.windowID) }
                    }
                    Toggle("Developer mode", isOn: $developerMode)
                }
                HStack {
                    Text("Walk through the easy setup options again.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Setup assistant…") {
                        // The sheet lives on the main window; close Settings so it's in front.
                        coach.isShowingSetup = true
                        NSApp.keyWindow?.performClose(nil)
                    }
                }
            } header: {
                Text("Tools")
            }
            #else
            Section {
                Button {
                    coach.isShowingSetup = true
                } label: {
                    Label("Setup assistant", systemImage: "wand.and.stars")
                }
                // Developer tools stay hidden unless developer mode is on
                // (switch Library ⇄ Settings 4 times within 2 seconds).
                if developerMode {
                    NavigationLink(value: SettingsRoute.koreanCheck) {
                        Label("Korean check", systemImage: "checklist")
                    }
                    Toggle(isOn: $developerMode) {
                        Label("Developer mode", systemImage: "hammer")
                    }
                }
            } header: {
                Text("Tools")
            } footer: {
                Text(developerMode
                     ? "The setup assistant walks through the easy options again. Korean check tests the current model on real study tasks."
                     : "Walk through the easy setup options again.")
            }
            Section {
                NavigationLink(value: SettingsRoute.about) {
                    Label("About Lang Coach", systemImage: "info.circle")
                }
            }
            #endif
        }
        .formStyle(.grouped)
        .onAppear { keyInput = coach.key(for: coach.providerKind) }
        #if os(macOS)
        // On iPhone the sign-in sheet covers this view, so don't tie it to visibility.
        .onDisappear { signingIn?.cancel() }
        #endif
    }

    private var footerText: String {
        if coach.providerKind == .apple {
            return "Apple's on-device model handles everything: conversation, grading, and note distillation. It's free and private, but smaller than cloud models, so its Korean is simpler and long notes are trimmed to fit."
        }
        return "The chat model powers conversation practice. The quick-tasks model handles grading, sentence generation, vocab extraction, and note distillation — pick a cheaper model here to save on cost.\n\nLang Coach is fully local except for these AI requests. Your notes and flashcards never leave your \(Platform.deviceName) unless sent to the model you choose.\n\n\(perDeviceNote)"
    }

    /// Provider, models and key are stored per device and never synced.
    private var perDeviceNote: String {
        #if os(macOS)
        "These settings apply to this Mac only. Lang Coach on your iPhone keeps its own."
        #else
        "These settings apply to this iPhone only. Lang Coach on your Mac keeps its own."
        #endif
    }

    private var appleStatusSection: some View {
        Section("Status") {
            HStack(spacing: 6) {
                Circle()
                    .fill(coach.isReady ? Theme.success : Theme.warning)
                    .frame(width: 8, height: 8)
                Text(AppleOnDevice.unavailableReason ?? "Ready. Requests never leave this \(Platform.deviceName).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var keySection: some View {
        Section("API key") {
            if coach.providerKind == .openrouter {
                HStack {
                    if signingIn != nil {
                        ProgressView().controlSize(.small)
                        Text("Finish signing in in your browser…").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Cancel") { signingIn?.cancel(); signingIn = nil }
                    } else {
                        Text("Sign in to get a key automatically, or paste one below.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Sign in with OpenRouter") { startOpenRouterSignIn() }
                    }
                }
                if signingIn != nil {
                    OpenRouterReopenHint()
                }
                if let signInError {
                    Text(signInError).font(.caption).foregroundStyle(Theme.danger)
                }
            }
            SecureField("Paste your \(coach.providerKind.displayName) key", text: $keyInput)
                .textFieldStyle(.roundedBorder)
            HStack {
                Button("Get a key…") {
                    if let url = URL(string: coach.providerKind.apiKeyURL) { openURL(url) }
                }
                Spacer()
                if saved {
                    Label("Saved", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Theme.success)
                        .font(.caption)
                }
                Button("Save key") {
                    coach.setKey(keyInput, for: coach.providerKind)
                    saved = true
                }
                .keyboardShortcut(.defaultAction)
                .disabled(keyInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            #if os(iOS)
            // Two buttons in one Form row: borderless so a tap hits only one.
            .buttonStyle(.borderless)
            #endif
            HStack(spacing: 6) {
                Circle()
                    .fill(coach.isReady ? Theme.success : Theme.warning)
                    .frame(width: 8, height: 8)
                Text(coach.isReady ? "A key is stored in this \(Platform.deviceName)'s Keychain." : "No key stored yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func startOpenRouterSignIn() {
        signInError = nil
        signingIn = Task {
            do {
                try await coach.connectOpenRouter()
                keyInput = coach.key(for: .openrouter)
                saved = true
            } catch is CancellationError {
            } catch OpenRouterAuth.AuthError.cancelled {
            } catch {
                signInError = error.localizedDescription
            }
            signingIn = nil
        }
    }
}

struct AboutSettingsView: View {
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }
    private var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    }

    var body: some View {
        VStack(spacing: 16) {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Theme.brandGradient)
                .frame(width: 72, height: 72)
                .overlay(Text("한").font(.largeTitle.bold()).foregroundStyle(.white))
            Text("Lang Coach").font(.title2.bold())
            Text("Version \(version) (\(build))")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("A local-first Korean study companion built around your own class notes.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            Link("github.com/\(AppInfo.repo)",
                 destination: URL(string: "https://github.com/\(AppInfo.repo)")!)
                .font(.callout)
            Spacer()
            Text("Made by Isaac Smith · Copyright © 2026")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(30)
    }
}
