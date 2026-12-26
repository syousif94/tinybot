//
//  AIProxyAccount.swift
//  RoboCar
//
//  Signing in to Intelligram, reading the account's status and showing its dashboard.
//  The contract is intelligram/docs/APP_INTEGRATION.md.
//

import AuthenticationServices
import UIKit
import WebKit

struct AIProxyStatus {
    var email: String
    var usageToday: Double
    var limit: Double
    /// "active", "none" (no card) or "past_due".
    var billingStatus: String

    var summary: String {
        let spend = String(format: "$%.2f of $%.0f today", usageToday, limit)
        switch billingStatus {
        case "none": return "\(spend) · No card yet"
        case "past_due": return "\(spend) · Payment failed"
        default: return spend
        }
    }
}

enum AIProxyError: LocalizedError {
    case signedOut
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .signedOut: return "Intelligram signed this device out."
        case .failed(let message): return message
        }
    }
}

final class AIProxyAccount: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = AIProxyAccount()
    static let appID = "tinybot"
    static let callbackScheme = "tinybot"

    private var session: ASWebAuthenticationSession?
    private weak var anchor: UIWindow?

    /// The code in `tinybot://signin?code=123456`, which the "Open TinyBot" button of the sign-in email opens.
    /// Nil for anything else (the key comes back on `tinybot://aiproxy`, to the sign-in session only).
    static func signInCode(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == callbackScheme, url.host?.lowercased() == "signin",
              let code = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "code" })?.value,
              code.count == 6, code.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return code
    }

    /// The email's button brought TinyBot forward with the code. The sign-in page that asked for it is still
    /// open and is the browser's, so the code can't be typed there from here: it goes on the clipboard to paste.
    @discardableResult
    static func receiveSignInCode(_ url: URL) -> Bool {
        guard let code = signInCode(url) else { return false }
        UIPasteboard.general.string = code
        return true
    }

    /// Opens the sign-in page and saves the key it hands back. Returns false if the user closed the page.
    func signIn(server: AIProxyServer, from window: UIWindow?) async throws -> Bool {
        let state = UUID().uuidString
        var components = URLComponents(string: server.host + "/connect")!
        components.queryItems = [
            URLQueryItem(name: "app", value: Self.appID),
            URLQueryItem(name: "redirect_uri", value: "\(Self.callbackScheme)://aiproxy"),
            URLQueryItem(name: "state", value: state),
        ]
        anchor = window
        let callback: URL? = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: components.url!, callback: .customScheme(Self.callbackScheme)) { url, error in
                if let url {
                    continuation.resume(returning: url)
                } else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                    continuation.resume(returning: nil)
                } else {
                    continuation.resume(throwing: AIProxyError.failed(error?.localizedDescription ?? "Sign-in didn't finish."))
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.session = session
            if !session.start() {
                continuation.resume(throwing: AIProxyError.failed("Couldn't open the sign-in page."))
            }
        }
        session = nil
        guard let callback else { return false }
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard callback.host?.lowercased() == "aiproxy", value("state") == state, let key = value("key"), !key.isEmpty else {
            throw AIProxyError.failed("The sign-in reply wasn't valid. Try again.")
        }
        let store = AISettingsStore.shared
        guard store.proxyServer == server else { return false }
        store.signInToProxy(key: key, email: value("email"))
        return true
    }

    /// The account behind the saved key. Throws `signedOut` when the key was revoked.
    func status(server: AIProxyServer, key: String) async throws -> AIProxyStatus {
        var request = URLRequest(url: URL(string: server.baseURL + "/key")!)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw AIProxyError.signedOut }
        guard status == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let account = json["data"] as? [String: Any] else {
            throw AIProxyError.failed("Intelligram didn't answer (\(status)).")
        }
        return AIProxyStatus(email: account["email"] as? String ?? "",
                             usageToday: (account["usage_today"] as? NSNumber)?.doubleValue ?? 0,
                             limit: (account["limit"] as? NSNumber)?.doubleValue ?? 0,
                             billingStatus: account["billing_status"] as? String ?? "active")
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        anchor ?? ASPresentationAnchor()
    }
}

/// The account dashboard (card, receipts, daily limit), signed in with the key in a header and nothing left behind.
final class AIProxyManageViewController: UIViewController {
    private let server: AIProxyServer
    private let key: String
    var onClose: (() -> Void)?

    init(server: AIProxyServer, key: String) {
        self.server = server
        self.key = key
        super.init(nibName: nil, bundle: nil)
        title = "Intelligram Account"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: view.bounds, configuration: configuration)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(webView)
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        var request = URLRequest(url: URL(string: server.host + "/manage")!)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        webView.load(request)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || navigationController?.isBeingDismissed == true { onClose?() }
    }
}
