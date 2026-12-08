import SwiftUI
#if os(macOS)
import AppKit
#endif

/// First-run "Choose how Lang Coach thinks" sheet: ways to get AI working
/// without touching developer consoles — free Lang Coach Cloud, Apple's
/// on-device model, one-click OpenRouter sign-in, or a guided free Gemini key.
/// Each cloud option shows who receives the user's data (`AIConsent`), and
/// choosing it is the user's OK. A provider that's set up but not yet allowed
/// (e.g. a key saved before consent existed) gets its own card at the top.
struct AISetupView: View {
    @Environment(Coach.self) private var coach
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(AppNavigator.self) private var navigator

    @State private var openRouterTask: Task<Void, Never>?
    @State private var openRouterError: String?
    @State private var geminiKey = ""
    @State private var geminiState: GeminiState = .idle
    @State private var connectedLabel: String?
    @State private var cloudWorking = false
    @State private var cloudError: String?
    @State private var confirmedAdult = AIConsent.isAdultConfirmed

    private enum GeminiState: Equatable {
        case idle, checking, ok, failed(String)
    }

    var body: some View {
        #if os(macOS)
        options
            .padding(24)
            .frame(width: 560)
            .onDisappear { openRouterTask?.cancel() }
        #else
        // A full-height sheet that scrolls; sign-in's own sheet covers this one,
        // so sign-in isn't cancelled on disappear here.
        ScrollView {
            options.padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
        .interactiveDismissDisabled(openRouterTask != nil)
        #endif
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let connectedLabel {
                connectedBanner(connectedLabel)
            } else if coach.needsConsent {
                consentCard
            }
            if cloudAvailable {
                cloudCard
            }
            appleCard
            openRouterCard
            geminiCard
            footer
        }
    }

    // MARK: - Header / footer

    private var header: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Theme.brandGradient)
                .frame(width: 40, height: 40)
                .overlay(Text("한").font(.title2.weight(.bold)).foregroundStyle(.white))
            VStack(alignment: .leading, spacing: 2) {
                Text("Choose how Lang Coach thinks").font(.title3.weight(.semibold))
                Text("Pick one. You can change it later in Settings.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func connectedBanner(_ label: String) -> some View {
        Label("Connected to \(label). You're ready to practice.", systemImage: "checkmark.circle.fill")
            .font(.callout.weight(.medium))
            .foregroundStyle(Theme.success)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.success.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    private var footer: some View {
        HStack {
            Button("I already have an API key") {
                coach.markSetupDismissed()
                dismiss()
                // Let this sheet finish closing before Settings opens (a sheet on iOS).
                Task {
                    try? await Task.sleep(nanoseconds: 450_000_000)
                    navigator.showingSettings = true
                }
            }
            .linkButtonStyle()
            .font(.caption)
            Spacer()
            Button(connectedLabel == nil ? "Not now" : "Done") {
                coach.markSetupDismissed()
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.top, 4)
    }

    // MARK: - Consent for an already set-up provider

    private var consentCard: some View {
        let kind = coach.providerKind
        return OptionCard(
            icon: "hand.raised",
            title: "Keep using \(kind.displayName)?",
            badge: "Needs your OK",
            highlighted: true
        ) {
            Text(AIConsent.disclosure(for: kind))
            let askAge = AIConsent.requiresAdult(kind)
            if askAge { AdultCheck(isOn: $confirmedAdult) }
            Button("Allow") {
                if askAge { AIConsent.confirmAdult() }
                coach.grantConsent(for: kind)
                finish(kind.displayName)
            }
            .buttonStyle(.borderedProminent)
            .disabled(askAge && !confirmedAdult)
        }
    }

    // MARK: - Option 0: Lang Coach Cloud (free)

    /// Only when this build knows where the server is.
    private var cloudAvailable: Bool { coach.hosted.baseURL != nil }

    private var cloudCard: some View {
        OptionCard(
            icon: "cloud",
            title: "Lang Coach Cloud",
            badge: "Recommended · free · no setup",
            highlighted: true
        ) {
            Text("A good cloud model, free, with a daily allowance. No account or key needed.")
            Text(AIConsent.disclosure(for: .hosted))
                .font(.caption)
                .foregroundStyle(.secondary)
            AdultCheck(isOn: $confirmedAdult)
            HStack(spacing: 10) {
                Button("Agree and turn on") { startCloud() }
                    .buttonStyle(.borderedProminent)
                    .disabled(cloudWorking || !confirmedAdult)
                if cloudWorking { ProgressView().controlSize(.small) }
            }
            if let cloudError {
                Text(cloudError).font(.caption).foregroundStyle(Theme.danger)
            }
        }
    }

    private func startCloud() {
        cloudError = nil
        AIConsent.confirmAdult()
        cloudWorking = true
        Task {
            defer { cloudWorking = false }
            do {
                try await coach.connectCloud()
                finish("Lang Coach Cloud")
            } catch {
                cloudError = error.localizedDescription
            }
        }
    }

    // MARK: - Option 1: Apple on-device

    private var appleCard: some View {
        let reason = OnDeviceModel.unavailableReason
        return OptionCard(
            icon: Self.deviceIcon,
            title: "On this \(AppInfo.deviceKind)",
            badge: "Free · offline · basic",
            highlighted: false
        ) {
            Text("Uses Apple Intelligence, so nothing leaves your \(AppInfo.deviceKind). It's a small model: fine for word lookups and simple chats, but its Korean is much weaker than the cloud options.")
            if let reason {
                Label(reason, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Button("Use on-device model") {
                    coach.switchProvider(to: .onDevice)
                    finish("Apple Intelligence")
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    // MARK: - Option 2: OpenRouter

    private var openRouterCard: some View {
        OptionCard(
            icon: "person.crop.circle.badge.checkmark",
            title: "Sign in with OpenRouter",
            badge: "One click · free models",
            highlighted: false
        ) {
            Text("Sign in with Google or email in your browser. No key to copy. Free models allow about 50 requests a day.")
            Text(AIConsent.disclosure(for: .openrouter))
                .font(.caption)
                .foregroundStyle(.secondary)
            #if os(iOS)
            Text("New to OpenRouter? After creating your account, close the page and tap Sign in again.")
                .font(.caption)
                .foregroundStyle(.secondary)
            #endif
            HStack(spacing: 10) {
                if openRouterTask != nil {
                    ProgressView().controlSize(.small)
                    Text("Finish signing in in your browser…").font(.caption).foregroundStyle(.secondary)
                    Button("Cancel") {
                        openRouterTask?.cancel()
                        openRouterTask = nil
                    }
                    .controlSize(.small)
                    Spacer(minLength: 0)
                } else {
                    Button {
                        startOpenRouter()
                    } label: {
                        Label("Sign in", systemImage: "arrow.up.forward.app")
                    }
                }
            }
            if openRouterTask != nil {
                OpenRouterReopenHint()
            }
            if let openRouterError {
                Text(openRouterError).font(.caption).foregroundStyle(Theme.danger)
            }
        }
    }

    private func startOpenRouter() {
        openRouterError = nil
        openRouterTask = Task {
            do {
                try await coach.connectOpenRouter()
                coach.grantConsent(for: .openrouter)
                finish("OpenRouter")
            } catch is CancellationError {
            } catch OpenRouterAuth.AuthError.cancelled {
            } catch {
                openRouterError = error.localizedDescription
            }
            openRouterTask = nil
        }
    }

    // MARK: - Option 3: Gemini key

    private var geminiCard: some View {
        OptionCard(
            icon: "key",
            title: "Free Google Gemini key",
            badge: cloudAvailable ? "Free · about 1 minute" : "Recommended · about 1 minute",
            highlighted: !cloudAvailable
        ) {
            VStack(alignment: .leading, spacing: 3) {
                Text("1. Open Google AI Studio and sign in with Google.")
                #if os(macOS)
                Text("2. Click **Create API key**, then copy it.")
                Text("3. Come back and click **Paste**.")
                #else
                Text("2. Tap **Create API key**, then copy it.")
                Text("3. Come back and tap **Paste**.")
                #endif
            }
            .fixedSize(horizontal: false, vertical: true)
            #if os(macOS)
            HStack(spacing: 8) {
                openAIStudioButton
                keyField
                Button("Paste") {
                    if let s = NSPasteboard.general.string(forType: .string) { useGeminiKey(s) }
                }
            }
            #else
            openAIStudioButton
            HStack(spacing: 8) {
                keyField
                // The system Paste button reads the clipboard without the
                // "Allow Paste" prompt.
                PasteButton(payloadType: String.self) { strings in
                    if let s = strings.first { useGeminiKey(s) }
                }
                .labelStyle(.titleOnly)
            }
            #endif
            geminiStatus
            Text(AIConsent.disclosure(for: .gemini))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var openAIStudioButton: some View {
        Button {
            if let url = URL(string: LLMProviderKind.gemini.apiKeyURL) { openURL(url) }
        } label: {
            Label("Open AI Studio", systemImage: "arrow.up.forward.app")
        }
    }

    private var keyField: some View {
        SecureField("Your key", text: $geminiKey)
            .textFieldStyle(.roundedBorder)
            .onSubmit { checkGemini() }
    }

    private func useGeminiKey(_ raw: String) {
        geminiKey = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        checkGemini()
    }

    private static var deviceIcon: String {
        #if os(macOS)
        "laptopcomputer"
        #else
        "iphone"
        #endif
    }

    @ViewBuilder
    private var geminiStatus: some View {
        switch geminiState {
        case .idle:
            if !geminiKey.isEmpty {
                Button("Check key") { checkGemini() }.controlSize(.small)
            }
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Checking your key…").font(.caption).foregroundStyle(.secondary)
            }
        case .ok:
            Label("Key works.", systemImage: "checkmark.circle.fill")
                .font(.caption).foregroundStyle(Theme.success)
        case .failed(let message):
            Text(message).font(.caption).foregroundStyle(Theme.danger)
        }
    }

    private func checkGemini() {
        let key = geminiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, geminiState != .checking else { return }
        geminiState = .checking
        Task {
            do {
                try await coach.connectGemini(key: key)
                coach.grantConsent(for: .gemini)
                geminiState = .ok
                finish("Google Gemini")
            } catch {
                geminiState = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Finish

    private func finish(_ label: String) {
        coach.markSetupDismissed()
        connectedLabel = label
        Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            dismiss()
        }
    }
}

/// Shown while OpenRouter sign-in is waiting. OpenRouter doesn't return new
/// users to the app after they create an account, so offer to reopen the page.
struct OpenRouterReopenHint: View {
    var body: some View {
        // On iPhone the sign-in sheet covers this hint; closing it cancels and
        // "Sign in" starts over (see the OpenRouter card).
        #if os(macOS)
        HStack(spacing: 6) {
            Text("Just created an account?")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Open sign-in again") { OpenRouterAuth.reopenSignInPage() }
                .linkButtonStyle()
                .font(.caption)
        }
        #endif
    }
}

/// One option in the setup sheet: icon, title, badge, and free-form body.
private struct OptionCard<Content: View>: View {
    let icon: String
    let title: String
    let badge: String
    let highlighted: Bool
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(highlighted ? Theme.accent : .secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(title).font(.headline)
                    Text(badge)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background((highlighted ? Theme.success : Color.secondary).opacity(0.15), in: Capsule())
                        .foregroundStyle(highlighted ? Theme.success : .secondary)
                }
                content
                    .font(.callout)
                    .foregroundStyle(.primary)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(highlighted ? Theme.accent : Color.secondary.opacity(0.25),
                              lineWidth: highlighted ? 2 : 1)
        )
    }
}

/// "I'm 18 or older", asked before Lang Coach Cloud is turned on or allowed
/// (`AIConsent.requiresAdult`); the button it guards stays disabled until it's on.
struct AdultCheck: View {
    @Binding var isOn: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("I'm 18 or older", isOn: $isOn)
            Text(AIConsent.adultNote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
