import SwiftData
import SwiftUI

/// Settings: a tabbed window on macOS, a single scrolling form on iOS.
struct SettingsView: View {
    var body: some View {
        #if os(macOS)
        TabView {
            Form { AISettingsSections() }
                .formStyle(.grouped)
                .tabItem { Label("AI", systemImage: "sparkles") }
            Form {
                PracticeSettingsSections()
                SyncSettingsSections()
            }
            .formStyle(.grouped)
            .tabItem { Label("Practice & Sync", systemImage: "arrow.triangle.2.circlepath") }
            AboutSettingsView()
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 560, height: 560)
        #else
        Form {
            AISettingsSections()
            PracticeSettingsSections()
            SyncSettingsSections()
            Section {
                AboutSettingsView()
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            }
        }
        #endif
    }
}

// MARK: - AI

private struct AISettingsSections: View {
    @Environment(Coach.self) private var coach
    @Environment(AppNavigator.self) private var navigator
    @Environment(\.openURL) private var openURL
    @AppStorage(DeveloperMode.key) private var developerMode = false

    @State private var keyInput = ""
    @State private var saved = false
    @State private var signingIn: Task<Void, Never>?
    @State private var signInError: String?
    @State private var confirmedAdult = AIConsent.isAdultConfirmed

    var body: some View {
        @Bindable var coach = coach
        Section {
            Picker("Provider", selection: Binding(
                get: { coach.providerKind },
                set: { newValue in
                    coach.switchProvider(to: newValue)
                    keyInput = coach.key(for: newValue)
                    saved = false
                }
            )) {
                ForEach(LLMProviderKind.allCases) { kind in
                    Text(kind.displayName).tag(kind)
                }
            }
            if coach.providerKind.usesAPIKey {
                modelPicker("Chat model", selection: $coach.model)
                modelPicker("Quick-tasks model", selection: $coach.quickModel)
            }
            if coach.needsConsent {
                consentRow
            }
        } header: {
            Text("Coaching engine")
        } footer: {
            Text(engineFooter)
        }

        switch coach.providerKind {
        case .gemini, .openrouter, .claude, .openai:
            apiKeySection
        case .hosted:
            HostedAccountSection()
        case .onDevice:
            Section("On-device model") {
                statusRow(ok: OnDeviceModel.isAvailable,
                          text: OnDeviceModel.unavailableReason ?? "Apple Intelligence is ready. Nothing leaves this device.")
            }
        }

        if coach.providerKind != .onDevice {
            Section {
                Toggle("Use on-device AI when offline", isOn: $coach.useOnDeviceWhenOffline)
                statusRow(ok: OnDeviceModel.isAvailable,
                          text: OnDeviceModel.unavailableReason ?? "On-device model available.")
            } header: {
                Text("Offline")
            } footer: {
                Text("With no connection, conversation and grading fall back to Apple's on-device model where the device supports it. It's less capable than a cloud model, so replies are simpler. Flashcards, quizzes, the number trainer and saved sentences never need a connection.")
            }
        }

        toolsSection
    }

    /// Nothing is sent to a cloud provider until the user allows it (`AIConsent`).
    private var consentRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Needs your OK", systemImage: "hand.raised")
                .font(.callout.weight(.medium))
                .foregroundStyle(Theme.warning)
            Text(AIConsent.disclosure(for: coach.providerKind))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            let askAge = AIConsent.requiresAdult(coach.providerKind)
            if askAge { AdultCheck(isOn: $confirmedAdult) }
            Button("Allow") {
                if askAge { AIConsent.confirmAdult() }
                coach.grantConsent(for: coach.providerKind)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(askAge && !confirmedAdult)
        }
        .padding(.vertical, 4)
    }

    /// The setup assistant for everyone; the Korean check only in developer mode
    /// (Today ⇄ Library 4 times within 2 seconds), since a run costs ~70 requests.
    private var toolsSection: some View {
        Section {
            Button {
                openSetupAssistant()
            } label: {
                Label("Setup assistant", systemImage: "wand.and.stars")
            }
            if developerMode {
                #if os(macOS)
                Button {
                    navigator.showingKoreanCheck = true
                } label: {
                    Label("Korean check…", systemImage: "checklist")
                }
                #else
                NavigationLink {
                    KoreanEvalView()
                } label: {
                    Label("Korean check", systemImage: "checklist")
                }
                #endif
                Toggle(isOn: $developerMode) {
                    Label("Developer mode", systemImage: "hammer")
                }
            }
        } header: {
            Text("Tools")
        } footer: {
            Text(developerMode
                 ? "The setup assistant walks through the easy options again. Korean check tests the current model on real study tasks."
                 : "Walk through the easy setup options again: on-device, OpenRouter sign-in, or a free Gemini key.")
        }
        .buttonStyle(.borderless)
    }

    /// The setup sheet lives on the main window, so get Settings out of the way first.
    private func openSetupAssistant() {
        #if os(macOS)
        coach.isShowingSetup = true
        NSApp.keyWindow?.performClose(nil)
        #else
        navigator.showingSettings = false
        Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            coach.isShowingSetup = true
        }
        #endif
    }

    private var engineFooter: String {
        switch coach.providerKind {
        case .hosted:
            return "Lang Coach Cloud runs the AI for you, free, with a daily allowance. No account or API key needed."
        case .onDevice:
            return "Everything runs on this device using Apple Intelligence: free, private and offline. It's a small model, fine for word lookups and simple chats; for real conversation practice use a cloud provider (a free Gemini key works well)."
        default:
            return "Bring your own API key. The chat model powers conversation practice; the quick-tasks model handles grading, sentence generation, vocab extraction and note distillation — pick a cheaper model there to save on cost. You pay your provider directly."
        }
    }

    private func modelPicker(_ title: String, selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            ForEach(coach.providerKind.suggestedModels, id: \.self) { m in
                Text(m).tag(m)
            }
            if !coach.providerKind.suggestedModels.contains(selection.wrappedValue) {
                Text(selection.wrappedValue).tag(selection.wrappedValue)
            }
        }
    }

    private var apiKeySection: some View {
        Section {
            if coach.providerKind == .openrouter {
                openRouterSignIn
            }
            SecureField("Paste your \(coach.providerKind.displayName) key", text: $keyInput)
                .answerInput()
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
                .disabled(keyInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .buttonStyle(.borderless)
            statusRow(ok: coach.hasCredentials,
                      text: coach.hasCredentials ? "A key is stored in your Keychain." : "No key stored yet.")
            if coach.hasCredentials {
                Button("Remove key", role: .destructive) {
                    coach.setKey("", for: coach.providerKind)
                    keyInput = ""
                    saved = false
                }
                .buttonStyle(.borderless)
            }
        } header: {
            Text("API key")
        } footer: {
            Text("Keys live only in the Keychain. If iCloud Keychain is on, a key saved here is available on your other devices too.")
        }
        .onAppear { keyInput = coach.key(for: coach.providerKind) }
    }

    @ViewBuilder
    private var openRouterSignIn: some View {
        HStack {
            if signingIn != nil {
                ProgressView().controlSize(.small)
                Text("Finish signing in…").font(.caption).foregroundStyle(.secondary)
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
        .buttonStyle(.borderless)
        if signingIn != nil {
            OpenRouterReopenHint()
        }
        if let signInError {
            Text(signInError).font(.caption).foregroundStyle(Theme.danger)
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

    private func statusRow(ok: Bool, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle()
                .fill(ok ? Theme.success : Theme.warning)
                .frame(width: 8, height: 8)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Turning on Lang Coach Cloud (free, or with an invite in developer mode) and
/// the allowance display.
private struct HostedAccountSection: View {
    @Environment(Coach.self) private var coach
    @AppStorage(DeveloperMode.key) private var developerMode = false

    @State private var inviteCode = ""
    @State private var working = false
    @State private var errorText: String?
    @State private var confirmedAdult = AIConsent.isAdultConfirmed

    var body: some View {
        let hosted = coach.hosted
        @Bindable var account = hosted
        Section {
            if hosted.isSignedIn {
                LabeledContent("Plan", value: hosted.label ?? "Free")
                if let allowance = hosted.allowance {
                    allowanceRow("Today", allowance.daily)
                    allowanceRow("This month", allowance.monthly)
                }
                Button("Refresh allowance") { refresh() }
                    .buttonStyle(.borderless)
                    .disabled(working)
                Button("Turn off Lang Coach Cloud", role: .destructive) {
                    working = true
                    Task {
                        await hosted.turnOff()
                        coach.hostedAccountChanged()
                        working = false
                    }
                }
                .buttonStyle(.borderless)
                .disabled(working)
            } else {
                if HostedConfig.defaultBaseURL.isEmpty || developerMode {
                    TextField("Server address (https://…)", text: $account.baseURLOverride)
                        .urlInput()
                }
                AdultCheck(isOn: $confirmedAdult)
                Button {
                    turnOn()
                } label: {
                    if working {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Agree and turn on")
                    }
                }
                .disabled(working || hosted.baseURL == nil || !confirmedAdult)
                // Invites (larger allowances for friends) are a maintainer tool.
                if developerMode {
                    TextField("Invite code", text: $inviteCode)
                        .answerInput()
                    Button("Activate invite") { redeem() }
                        .disabled(working || inviteCode.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            if let errorText {
                Text(errorText).font(.caption).foregroundStyle(Theme.danger)
            }
        } header: {
            Text("Lang Coach Cloud")
        } footer: {
            Text(hosted.isSignedIn
                 ? "This device has its own access token (in the Keychain) with a daily and monthly allowance. When it runs out, Lang Coach answers on-device or with your own key until it resets."
                 : AIConsent.disclosure(for: .hosted))
        }
        .task {
            if hosted.isSignedIn, hosted.allowance == nil { refresh() }
        }
    }

    private func allowanceRow(_ title: String, _ window: HostedAccount.Allowance.Window) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int((window.fractionUsed * 100).rounded()))% used")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .font(.callout)
            ProgressView(value: window.fractionUsed)
                .tint(window.fractionUsed > 0.9 ? Theme.danger : Theme.accent)
        }
    }

    private func turnOn() {
        errorText = nil
        AIConsent.confirmAdult()
        working = true
        Task {
            defer { working = false }
            do {
                try await coach.connectCloud()
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    private func redeem() {
        errorText = nil
        working = true
        Task {
            defer { working = false }
            do {
                try await coach.hosted.redeem(
                    inviteCode: inviteCode.trimmingCharacters(in: .whitespacesAndNewlines),
                    deviceName: AppInfo.deviceName)
                inviteCode = ""
                coach.grantConsent(for: .hosted)
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    private func refresh() {
        errorText = nil
        working = true
        Task {
            defer { working = false }
            do {
                try await coach.hosted.refreshAllowance()
            } catch {
                errorText = error.localizedDescription
                coach.hostedAccountChanged()
            }
        }
    }
}

// MARK: - Practice

private struct PracticeSettingsSections: View {
    @AppStorage("dailyGoal") private var dailyGoal = 30
    @AppStorage("study.autoSpeak") private var autoSpeak = false

    var body: some View {
        @Bindable var speaker = Speaker.shared
        Section {
            Picker("Daily goal", selection: $dailyGoal) {
                ForEach([10, 20, 30, 50, 80], id: \.self) { Text("\($0) items").tag($0) }
            }
            Toggle("Speak Korean automatically on flashcards", isOn: $autoSpeak)
            VStack(alignment: .leading, spacing: 4) {
                Text("Speaking speed")
                HStack {
                    Image(systemName: "tortoise").foregroundStyle(.secondary)
                    Slider(value: $speaker.rate, in: 0.25...0.6)
                    Image(systemName: "hare").foregroundStyle(.secondary)
                }
            }
            Button("Test voice") { Speaker.shared.speak("안녕하세요! 만나서 반갑습니다.") }
                .buttonStyle(.borderless)
        } header: {
            Text("Practice")
        } footer: {
            Text(Speaker.shared.hasKoreanVoice
                 ? "Speech uses the Korean voice on this device and works offline. For a more natural voice, download an Enhanced or Premium Korean voice in system Settings ▸ Accessibility ▸ Spoken Content."
                 : "No Korean voice is installed. Add one in system Settings ▸ Accessibility ▸ Spoken Content ▸ Voices to hear cards and numbers read aloud.")
        }
        HanjaSettingsSection()
    }
}

/// The Hanja mode switch. Off by default: with it off, hanja appears nowhere.
private struct HanjaSettingsSection: View {
    @AppStorage(HanjaMode.key) private var hanjaMode = false
    @Environment(NoteProcessor.self) private var processor

    var body: some View {
        Section {
            Toggle("Show hanja", isOn: $hanjaMode)
                .onChange(of: hanjaMode) { _, on in
                    if on { processor.annotateHanjaPending() }
                }
        } header: {
            Text("Hanja")
        } footer: {
            Text("Shows the Chinese characters behind Sino-Korean words — in word lookups and on the back of flashcards — and adds Roots to Flashcards, for studying the characters your words share. Hanja is looked up with your AI provider.")
        }
    }
}

// MARK: - Sync

private struct SyncSettingsSections: View {
    @Environment(SyncMonitor.self) private var syncMonitor
    @Environment(AppNavigator.self) private var navigator
    @AppStorage(Persistence.iCloudEnabledKey) private var iCloudEnabled = true

    var body: some View {
        Section {
            Toggle("Sync with iCloud", isOn: $iCloudEnabled)
            HStack(spacing: 8) {
                Image(systemName: syncMonitor.symbol).foregroundStyle(Theme.accent)
                Text(syncMonitor.summary).font(.caption).foregroundStyle(.secondary)
            }
            if iCloudEnabled != (syncMonitor.mode == .iCloud), Persistence.hasCloudEntitlement {
                Label("Quit and reopen Lang Coach to apply this change.", systemImage: "arrow.clockwise")
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
            }
        } header: {
            Text("Sync")
        } footer: {
            Text("Your library, flashcards, review progress, chats and saved sentences are stored in your private iCloud and kept in step across your Mac and iPhone. Lang Coach has no server of its own for your data. Google Drive and folder sources are managed from Library ▸ Sync & sources.")
        }
    }
}

// MARK: - About

private struct AboutSettingsView: View {
    var body: some View {
        VStack(spacing: 14) {
            BrandMark(size: 72)
            Text("Lang Coach").font(.title2.bold())
            Text("Version \(AppInfo.version) (\(AppInfo.build))")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("A local-first Korean study companion built around your own class notes.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            Link("github.com/\(AppInfo.repo)", destination: AppInfo.repoURL)
                .font(.callout)
            Link("Privacy policy", destination: AppInfo.privacyURL)
                .font(.callout)
            Text("Made by Isaac Smith · Copyright © 2026")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(24)
    }
}
