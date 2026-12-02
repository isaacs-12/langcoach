import Foundation
import Network
import CryptoKit
#if os(macOS)
import AppKit
#else
import AuthenticationServices
import UIKit
#endif

/// "Sign in with OpenRouter": OAuth PKCE that hands the app a user-owned API key,
/// so non-technical users never copy or paste a key.
///
/// OpenRouter documents only `http://localhost:<port>` callbacks (not custom URL
/// schemes), so the redirect is caught on a short-lived loopback listener
/// (RFC 8252 §7.3) that only accepts local connections and closes as soon as the
/// code arrives.
///
/// On the Mac the sign-in page opens in the user's browser. On iPhone, Safari in
/// the foreground would suspend the app (and its listener), so the page opens in
/// an `ASWebAuthenticationSession` sheet instead: the app stays in the
/// foreground underneath, the sheet's browser loads the localhost redirect from
/// the listener, and the sheet is closed once the code arrives.
enum OpenRouterAuth {
    enum AuthError: LocalizedError {
        case cancelled, timedOut, noCode, listenerFailed(String)

        var errorDescription: String? {
            switch self {
            case .cancelled: return "Sign-in was cancelled."
            case .timedOut: return "Sign-in timed out. Try again."
            case .noCode: return "OpenRouter didn't return a sign-in code. Try again."
            case .listenerFailed(let why): return "Couldn't start sign-in: \(why)"
            }
        }
    }

    /// The in-flight sign-in page. New users who create an account on that page
    /// aren't sent back to the callback afterwards, so the UI offers to reopen
    /// it: once signed in, OpenRouter goes straight to the authorize step.
    @MainActor private(set) static var pendingSignInURL: URL?

    @MainActor static func reopenSignInPage() {
        guard let url = pendingSignInURL else { return }
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        SignInSheet.shared.present(url, onClose: SignInSheet.shared.onClose)
        #endif
    }

    /// Runs the full flow and returns the new API key. The generous timeout
    /// leaves room for creating an account (and verifying email) mid-flow.
    static func signIn(timeout: TimeInterval = 900) async throws -> String {
        let verifier = PKCE.makeVerifier()
        let receiver = LoopbackReceiver()
        let port = try await receiver.start()

        var components = URLComponents(string: "https://openrouter.ai/auth")!
        components.queryItems = [
            URLQueryItem(name: "callback_url", value: "http://localhost:\(port)/callback"),
            URLQueryItem(name: "code_challenge", value: PKCE.challenge(for: verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "key_label", value: "Lang Coach"),
        ]
        let url = components.url!
        await MainActor.run {
            pendingSignInURL = url
            #if os(macOS)
            NSWorkspace.shared.open(url)
            #else
            // Closing the sheet cancels sign-in, as is usual on iPhone.
            SignInSheet.shared.present(url, onClose: { receiver.cancel() })
            #endif
        }

        do {
            let code = try await withTaskCancellationHandler {
                try await receiver.waitForCode(timeout: timeout)
            } onCancel: {
                receiver.cancel()
            }
            await MainActor.run { finishPresentation() }
            return try await exchange(code: code, verifier: verifier)
        } catch {
            await MainActor.run { finishPresentation() }
            throw error
        }
    }

    @MainActor private static func finishPresentation() {
        pendingSignInURL = nil
        #if os(iOS)
        SignInSheet.shared.dismiss()
        #endif
    }

    private struct KeyResponse: Decodable { let key: String }

    private static func exchange(code: String, verifier: String) async throws -> String {
        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/auth/keys")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "code": code,
            "code_verifier": verifier,
            "code_challenge_method": "S256",
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        try HTTPHelper.validate(response, data: data)
        guard let key = try? JSONDecoder().decode(KeyResponse.self, from: data).key, !key.isEmpty else {
            throw LLMError.badResponse(String(data: data, encoding: .utf8) ?? "—")
        }
        return key
    }
}

#if os(iOS)
/// Presents the OpenRouter sign-in page in an in-app browser sheet. Its callback
/// scheme never matches (the redirect goes to the loopback listener), so the
/// sheet stays up until the code arrives and `dismiss()` closes it, or the user
/// closes it themselves.
@MainActor
private final class SignInSheet: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = SignInSheet()

    private var session: ASWebAuthenticationSession?
    private var anchor: UIWindow?
    private(set) var onClose: () -> Void = {}

    func present(_ url: URL, onClose: @escaping () -> Void) {
        dismiss()
        self.onClose = onClose
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let window = scene?.keyWindow ?? scene?.windows.first else {
            onClose()
            return
        }
        anchor = window
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "langcoach") { [weak self] _, _ in
            // The sheet ended on its own (the user closed it, or it failed): stop
            // waiting. `dismiss()` clears `session` first, so ours doesn't land here.
            Task { @MainActor in
                guard let self, self.session != nil else { return }
                self.session = nil
                self.onClose()
            }
        }
        session.presentationContextProvider = self
        // Share Safari's cookies so a returning user is already signed in.
        session.prefersEphemeralWebBrowserSession = false
        self.session = session
        if !session.start() {
            self.session = nil
            onClose()
        }
    }

    func dismiss() {
        guard let session else { return }
        self.session = nil
        session.cancel()
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        // `present` only starts a session once it has found a window.
        MainActor.assumeIsolated { anchor! }
    }
}
#endif

enum PKCE {
    static func makeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// A one-shot local HTTP listener that waits for `GET /callback?code=…`.
/// All mutable state is confined to `queue`.
private final class LoopbackReceiver: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.byisaacs.LangCoach.openrouter-loopback")
    private var listener: NWListener?
    private var continuation: CheckedContinuation<String, Error>?
    private var result: Result<String, Error>?

    /// Starts listening on a random local port and returns it.
    func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        // The iOS Simulator can't apply the local-only policy (no NECP: the
        // listener resets every connection), so it's lifted there; real devices
        // and the Mac keep it.
        #if targetEnvironment(simulator)
        params.acceptLocalOnly = false
        #else
        params.acceptLocalOnly = true
        #endif
        let listener: NWListener
        do {
            listener = try NWListener(using: params, on: .any)
        } catch {
            throw OpenRouterAuth.AuthError.listenerFailed(error.localizedDescription)
        }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }

        return try await withCheckedThrowingContinuation { (ready: CheckedContinuation<UInt16, Error>) in
            queue.async {
                self.readyContinuation = ready
                listener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        if let port = listener.port?.rawValue {
                            self.resolveReady(.success(port))
                        } else {
                            self.resolveReady(.failure(OpenRouterAuth.AuthError.listenerFailed("no port")))
                        }
                    case .failed(let error):
                        let failure = OpenRouterAuth.AuthError.listenerFailed(error.localizedDescription)
                        self.resolveReady(.failure(failure))
                        self.finish(.failure(failure))
                    default:
                        break
                    }
                }
                listener.start(queue: self.queue)
            }
        }
    }

    private var readyContinuation: CheckedContinuation<UInt16, Error>?

    /// Must be called on `queue`. Resolves the start-up wait exactly once.
    private func resolveReady(_ outcome: Result<UInt16, Error>) {
        readyContinuation?.resume(with: outcome)
        readyContinuation = nil
    }

    func waitForCode(timeout: TimeInterval) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                if let result = self.result {
                    continuation.resume(with: result)
                    return
                }
                self.continuation = continuation
                self.queue.asyncAfter(deadline: .now() + timeout) {
                    self.finish(.failure(OpenRouterAuth.AuthError.timedOut))
                }
            }
        }
    }

    func cancel() {
        queue.async { self.finish(.failure(OpenRouterAuth.AuthError.cancelled)) }
    }

    /// Must be called on `queue`. Resolves exactly once.
    private func finish(_ outcome: Result<String, Error>) {
        guard result == nil else { return }
        result = outcome
        listener?.cancel()
        listener = nil
        continuation?.resume(with: outcome)
        continuation = nil
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self else { return }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let target = request.split(separator: "\r\n").first?.split(separator: " ").dropFirst().first
            let components = target.flatMap { URLComponents(string: "http://localhost\($0)") }

            guard let components, components.path == "/callback" else {
                // Browsers also ask for /favicon.ico etc. — ignore and keep waiting.
                Self.respond(connection, status: "404 Not Found", body: "")
                return
            }
            if let code = components.queryItems?.first(where: { $0.name == "code" })?.value, !code.isEmpty {
                Self.respond(connection, status: "200 OK", body: Self.page(
                    title: "You're connected",
                    message: "Lang Coach is signed in to OpenRouter. You can close this tab and go back to the app."))
                self.finish(.success(code))
            } else {
                Self.respond(connection, status: "400 Bad Request", body: Self.page(
                    title: "Sign-in didn't finish",
                    message: "Go back to Lang Coach and try again."))
                self.finish(.failure(OpenRouterAuth.AuthError.noCode))
            }
        }
    }

    private static func respond(_ connection: NWConnection, status: String, body: String) {
        let bytes = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bytes.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + bytes, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func page(title: String, message: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><title>Lang Coach</title>
        <style>body{font:16px -apple-system,system-ui,sans-serif;display:flex;min-height:90vh;
        align-items:center;justify-content:center;color:#222;background:#f6f6f8}
        div{text-align:center;max-width:420px}h1{font-size:22px;font-weight:600}
        @media(prefers-color-scheme:dark){body{background:#1c1c1e;color:#eee}}</style></head>
        <body><div><h1>\(title)</h1><p>\(message)</p></div></body></html>
        """
    }
}
