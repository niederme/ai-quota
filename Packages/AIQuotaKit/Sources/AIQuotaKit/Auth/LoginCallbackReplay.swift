import Foundation

/// Which sign-in callback a login window must keep for itself.
///
/// WebKit offers a user-initiated, cross-site, main-frame navigation to any
/// app that claims the link before loading it. A Safari "Add to Dock" web app
/// for the provider claims the whole site, so it takes the sign-in callback
/// and the login window never sees it. A request the app loads itself is not
/// offered to other apps, so the window cancels that one navigation and loads
/// the same request again.
struct LoginCallbackReplayRule: Sendable, Equatable {
    let host: String
    let path: String

    /// ChatGPT's sign-in ends by redirecting here from another host.
    static let codex = LoginCallbackReplayRule(host: "chatgpt.com", path: "/api/auth/callback/openai")

    /// Only the exact callback, arriving in the main frame from a known,
    /// different host, during a sign-in that is still running.
    func isEligible(url: URL?, isMainFrame: Bool, currentHost: String?, attemptActive: Bool) -> Bool {
        guard attemptActive, isMainFrame, let url,
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == host,
              url.path == path,
              let currentHost = currentHost?.lowercased(), !currentHost.isEmpty,
              currentHost != host
        else { return false }
        return true
    }
}

/// Identifies a replayed request where the navigation itself cannot be
/// compared. Holds the full URL, so it must never be logged.
struct LoginCallbackReplayFingerprint: Equatable, Sendable {
    let url: String
    let method: String

    init?(request: URLRequest) {
        guard let url = request.url else { return nil }
        self.url = url.absoluteString
        self.method = (request.httpMethod ?? "GET").uppercased()
    }
}

/// Tracks the one replay a web view may have in flight, so the replayed
/// request is let through and never replayed again.
///
/// State is per web view and is dropped when the replay ends, when another
/// navigation supersedes it, and when the sign-in attempt restarts.
@MainActor
final class LoginCallbackReplayGuard {
    enum Verdict: Equatable { case allow, replay }

    private struct Pending {
        weak var navigation: AnyObject?
        let fingerprint: LoginCallbackReplayFingerprint
        var fingerprintUsed = false
    }

    /// A replay that never commits must not be able to repeat without end.
    static let maximumReplaysBeforeCommit = 2

    private var pending: [ObjectIdentifier: Pending] = [:]
    private var replaysBeforeCommit: [ObjectIdentifier: Int] = [:]

    /// - Parameters:
    ///   - actionNavigation: the navigation this action belongs to, where the
    ///     system can say (macOS 27 and later); `nil` otherwise.
    ///   - eligible: whether the rule would replay this request.
    func verdict(for view: ObjectIdentifier,
                 fingerprint: LoginCallbackReplayFingerprint?,
                 actionNavigation: AnyObject?,
                 eligible: Bool) -> Verdict {
        if var current = pending[view] {
            // Every hop of our own replay belongs to the navigation that
            // load() returned.
            if let actionNavigation, let replayed = current.navigation, replayed === actionNavigation {
                return .allow
            }
            // Where the system cannot say, the replayed request is recognised
            // once by what it asks for.
            if !current.fingerprintUsed, let fingerprint, fingerprint == current.fingerprint {
                current.fingerprintUsed = true
                pending[view] = current
                return .allow
            }
            // Anything else has replaced the replay.
            pending[view] = nil
        }
        guard eligible, replaysBeforeCommit[view, default: 0] < Self.maximumReplaysBeforeCommit else { return .allow }
        return .replay
    }

    /// Records a replay that was actually started. Call only with the
    /// navigation that `load` returned.
    func didStartReplay(for view: ObjectIdentifier,
                        navigation: AnyObject,
                        fingerprint: LoginCallbackReplayFingerprint) {
        pending[view] = Pending(navigation: navigation, fingerprint: fingerprint)
        replaysBeforeCommit[view, default: 0] += 1
    }

    /// A page committed in this web view, so a later sign-in step may replay again.
    func didCommit(for view: ObjectIdentifier) { replaysBeforeCommit[view] = nil }

    /// The replayed navigation committed or failed.
    func navigationEnded(for view: ObjectIdentifier, navigation: AnyObject?) {
        guard let current = pending[view] else { return }
        if let navigation, let replayed = current.navigation, replayed === navigation {
            pending[view] = nil
        } else if current.navigation == nil {
            // The replayed navigation is gone, so nothing can match it.
            pending[view] = nil
        }
    }

    func isReplay(for view: ObjectIdentifier, navigation: AnyObject?) -> Bool {
        guard let navigation, let replayed = pending[view]?.navigation else { return false }
        return replayed === navigation
    }

    func hasPendingReplay(for view: ObjectIdentifier) -> Bool { pending[view] != nil }

    func reset(for view: ObjectIdentifier) {
        pending[view] = nil
        replaysBeforeCommit[view] = nil
    }

    func resetAll() {
        pending.removeAll()
        replaysBeforeCommit.removeAll()
    }
}
