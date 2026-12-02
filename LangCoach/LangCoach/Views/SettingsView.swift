import SwiftUI

struct SettingsView: View {
    @Environment(Coach.self) private var coach

    var body: some View {
        TabView {
            ProviderSettingsView()
                .tabItem { Label("AI Provider", systemImage: "sparkles") }
            AboutSettingsView()
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 560, height: 560)
    }
}

private struct ProviderSettingsView: View {
    @Environment(Coach.self) private var coach
    @State private var keyInput: String = ""
    @State private var saved = false
    @State private var signingIn: Task<Void, Never>?
    @State private var signInError: String?
    @Environment(\.openURL) private var openURL
    @Environment(\.openWindow) private var openWindow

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

            Section {
                HStack {
                    Text("See how well the current model handles Korean study tasks.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Run Korean check…") { openWindow(id: KoreanEvalView.windowID) }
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
        }
        .formStyle(.grouped)
        .onAppear { keyInput = coach.key(for: coach.providerKind) }
        .onDisappear { signingIn?.cancel() }
    }

    private var footerText: String {
        if coach.providerKind == .apple {
            return "Apple's on-device model handles everything: conversation, grading, and note distillation. It's free and private, but smaller than cloud models, so its Korean is simpler and long notes are trimmed to fit."
        }
        return "The chat model powers conversation practice. The quick-tasks model handles grading, sentence generation, vocab extraction, and note distillation — pick a cheaper model here to save on cost.\n\nLang Coach is fully local except for these AI requests. Your notes and flashcards never leave your Mac unless sent to the model you choose."
    }

    private var appleStatusSection: some View {
        Section("Status") {
            HStack(spacing: 6) {
                Circle()
                    .fill(coach.isReady ? Theme.success : Theme.warning)
                    .frame(width: 8, height: 8)
                Text(AppleOnDevice.unavailableReason ?? "Ready. Requests never leave this Mac.")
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
            HStack(spacing: 6) {
                Circle()
                    .fill(coach.isReady ? Theme.success : Theme.warning)
                    .frame(width: 8, height: 8)
                Text(coach.isReady ? "A key is stored in your macOS Keychain." : "No key stored yet.")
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

private struct AboutSettingsView: View {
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
            Link("github.com/\(UpdateChecker.repo)",
                 destination: URL(string: "https://github.com/\(UpdateChecker.repo)")!)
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
