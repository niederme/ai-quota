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
    /// What a request must be for loading it again to send what the original sends.
    enum Request: Sendable, Equatable {
        /// A redirect: the address is the whole request.
        case any
        /// A form post whose body the system has handed over in full. A post
        /// without its body, or with a body that can only be read once as a
        /// stream, is not loaded again: it would send something else.
        case postWithBufferedBody
    }

    let host: String
    /// The exact callback paths. Only paths seen being handed to another app
    /// belong here; a guessed path would replay requests nobody has checked.
    let paths: Set<String>
    let request: Request
    /// Whether a replay may only happen where the system can say which
    /// navigation an action belongs to (macOS 27 and later). Without that,
    /// the replayed request can only be recognised by its address and
    /// method, and two posts carrying different single-use codes look the
    /// same. Such a callback is left on its original path on older systems.
    let needsIdentifiableReplay: Bool
    /// The scheme and port the callback uses. Only tests use anything but
    /// https on its default port.
    let scheme: String
    let port: Int?

    init(host: String, paths: Set<String>, request: Request = .any, needsIdentifiableReplay: Bool = false,
         scheme: String = "https", port: Int? = nil) {
        self.host = host
        self.paths = paths
        self.request = request
        self.needsIdentifiableReplay = needsIdentifiableReplay
        self.scheme = scheme
        self.port = port
    }

    init(host: String, path: String) { self.init(host: host, paths: [path]) }

    /// ChatGPT's sign-in ends by redirecting here from another host.
    static let codex = LoginCallbackReplayRule(host: "chatgpt.com", path: "/api/auth/callback/openai")

    /// Sign in with Apple ends with Apple's page posting a form here. The
    /// form carries a code that works once, so it is only loaded again with
    /// its whole body and where the replay can be told apart with certainty.
    /// Claude's other sign-in methods are not listed: none has been seen to
    /// end in a navigation from another site in the sign-in window.
    static let claude = LoginCallbackReplayRule(host: "claude.ai", paths: ["/api/auth/apple/callback"],
                                                request: .postWithBufferedBody, needsIdentifiableReplay: true)

    /// Whether this request is of the kind the rule loads again.
    func accepts(_ request: URLRequest) -> Bool {
        switch self.request {
        case .any: return true
        case .postWithBufferedBody:
            return (request.httpMethod ?? "GET").uppercased() == "POST" && request.httpBody?.isEmpty == false
        }
    }

    /// Only the exact callback, arriving in the main frame from a known,
    /// different host, during a sign-in that is still running. `currentHost` is the host of
    /// the last page the web view committed.
    ///
    /// The path is compared after the usual normalising, so a trailing slash
    /// or a percent-encoded spelling of the same path still counts: the site
    /// would treat those as the same callback, and leaving one alone would let
    /// it go to the other app. Replaying a request only loads it here, so
    /// accepting an equivalent spelling costs nothing. An explicit port other
    /// than 443 and credentials in the address are not the callback.
    func isEligible(url: URL?, isMainFrame: Bool, currentHost: String?, attemptActive: Bool) -> Bool {
        guard attemptActive, isMainFrame, let url,
              url.scheme?.lowercased() == scheme,
              url.host?.lowercased() == host,
              port.map({ url.port == $0 }) ?? (url.port == nil || url.port == 443),
              url.user == nil, url.password == nil,
              paths.contains(url.path),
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
/// Two things are kept apart for each web view. *Recognition* answers "is
/// this action our own replay arriving?" and is given up as soon as anything
/// else turns up, and at the latest when the replay commits. *Tracking*
/// answers "did the replay we started fail?" and lasts until that navigation
/// finishes or fails, however many redirects come in between and whether or
/// not it has committed: a page can commit and still fail to finish loading.
/// Tracking also ends when another navigation commits in its place. Both are
/// dropped when the sign-in attempt restarts.
@MainActor
final class LoginCallbackReplayGuard {
    enum Verdict: Equatable { case allow, replay }

    private struct Pending {
        weak var navigation: AnyObject?
        let fingerprint: LoginCallbackReplayFingerprint
        var fingerprintUsed = false
    }

    private struct Tracked {
        weak var navigation: AnyObject?
        /// Another navigation has started in the same web view since.
        var overtaken = false
    }

    /// A replay that never commits must not be able to repeat without end.
    static let maximumReplaysBeforeCommit = 2

    private var pending: [ObjectIdentifier: Pending] = [:]
    private var tracked: [ObjectIdentifier: Tracked] = [:]
    private var replaysBeforeCommit: [ObjectIdentifier: Int] = [:]
    private var committedHosts: [ObjectIdentifier: String] = [:]

    /// The host of the page this web view last committed, which is where a
    /// navigation really comes from. The web view's own address cannot be
    /// used for this: during a redirect it may already name the destination.
    /// `nil` until a page has committed.
    func committedHost(for view: ObjectIdentifier) -> String? { committedHosts[view] }

    /// - Parameters:
    ///   - actionNavigation: the navigation this action belongs to, where the
    ///     system can say (macOS 27 and later); `nil` otherwise.
    ///   - eligible: whether the rule would replay this request.
    func verdict(for view: ObjectIdentifier,
                 fingerprint: LoginCallbackReplayFingerprint?,
                 actionNavigation: AnyObject?,
                 eligible: Bool) -> Verdict {
        if var current = pending[view] {
            if let replayed = current.navigation {
                if let actionNavigation {
                    // The system names the navigation: only our own replay
                    // passes, on every hop. A different navigation is a new
                    // one, however alike the request looks.
                    if replayed === actionNavigation { return .allow }
                } else if !current.fingerprintUsed, let fingerprint, fingerprint == current.fingerprint {
                    // The system cannot say, so the replayed request is
                    // recognised once by what it asks for.
                    current.fingerprintUsed = true
                    pending[view] = current
                    return .allow
                }
            }
            // The replay is gone, or something else has replaced it.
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
        tracked[view] = Tracked(navigation: navigation)
        replaysBeforeCommit[view, default: 0] += 1
    }

    /// A navigation started in this web view. Redirects of the replay belong
    /// to the replay's own navigation, so a different one means the replay
    /// has been overtaken.
    func navigationStarted(for view: ObjectIdentifier, navigation: AnyObject?) {
        guard let navigation, var current = tracked[view], let replayed = current.navigation,
              replayed !== navigation else { return }
        current.overtaken = true
        tracked[view] = current
    }

    /// A page committed in this web view, so a later sign-in step may replay
    /// again, and the page is now where the next navigation comes from.
    ///
    /// Committing ends recognition of the replay but not its tracking: it can
    /// still fail before it finishes. A different navigation committing has
    /// taken the replay's place, so the replay is no longer tracked at all.
    func didCommit(for view: ObjectIdentifier, navigation: AnyObject? = nil, host: String?) {
        replaysBeforeCommit[view] = nil
        if let host = host?.lowercased(), !host.isEmpty { committedHosts[view] = host } else { committedHosts[view] = nil }
        guard let navigation else { return }
        if let current = pending[view], current.navigation == nil || current.navigation === navigation {
            pending[view] = nil
        }
        if let current = tracked[view], current.navigation !== navigation { tracked[view] = nil }
    }

    /// Whether another navigation has started since the tracked replay did.
    func isOvertaken(for view: ObjectIdentifier) -> Bool { tracked[view]?.overtaken ?? false }

    /// A navigation finished or failed. Returns whether it was the replay
    /// this web view is tracking; any other navigation changes nothing.
    @discardableResult
    func navigationEnded(for view: ObjectIdentifier, navigation: AnyObject?) -> Bool {
        if let current = pending[view], current.navigation == nil { pending[view] = nil }
        guard isReplay(for: view, navigation: navigation) else {
            if let current = tracked[view], current.navigation == nil { tracked[view] = nil }
            return false
        }
        tracked[view] = nil
        if let current = pending[view], current.navigation === navigation { pending[view] = nil }
        return true
    }

    /// Whether this is the replay the web view is tracking, including after
    /// redirects have ended its recognition.
    func isReplay(for view: ObjectIdentifier, navigation: AnyObject?) -> Bool {
        guard let navigation, let replayed = tracked[view]?.navigation else { return false }
        return replayed === navigation
    }

    func hasPendingReplay(for view: ObjectIdentifier) -> Bool { pending[view] != nil }

    func reset(for view: ObjectIdentifier) {
        pending[view] = nil
        tracked[view] = nil
        replaysBeforeCommit[view] = nil
        committedHosts[view] = nil
    }

    func resetAll() {
        pending.removeAll()
        tracked.removeAll()
        replaysBeforeCommit.removeAll()
        committedHosts.removeAll()
    }
}

/// Whether a failed navigation should be put in front of the person signing in.
enum LoginCallbackReplayFailure {
    /// Only the replay this window is tracking counts. The callback it
    /// replaced always reports itself as cancelled and is never the tracked
    /// navigation, so it is ignored by identity, not by error code.
    ///
    /// A tracked replay reported as cancelled is ignored only when another
    /// navigation is known to have taken over in the same window; that one
    /// will report its own outcome. Cancelled with nothing else under way
    /// leaves the person with a sign-in that has stopped, so it asks for a
    /// retry like any other failure.
    static func needsRetry(isTrackedReplay: Bool, error: Error, overtaken: Bool) -> Bool {
        guard isTrackedReplay else { return false }
        let failure = error as NSError
        let cancelled = failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled
        return !(cancelled && overtaken)
    }
}
