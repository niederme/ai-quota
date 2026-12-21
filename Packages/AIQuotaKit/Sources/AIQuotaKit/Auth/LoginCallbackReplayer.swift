import WebKit

/// Decides, for one sign-in window, whether a navigation is the callback the
/// window must keep, and loads it again in place of the original when it is.
///
/// A navigation the app cancels is never offered to another app and is never
/// sent; the request the app loads in its place is sent once. Everything the
/// window's navigation delegate hears is passed on here so the replay can be
/// followed to its end.
@MainActor
final class LoginCallbackReplayer {
    struct Failure: Equatable {
        /// The failed navigation was the replay this window started.
        let wasReplay: Bool
        /// Another navigation had taken over in the same web view.
        let overtaken: Bool
        /// The sign-in has stopped and the person should be offered a retry.
        let needsRetry: Bool
    }

    let rule: LoginCallbackReplayRule
    private let replayGuard = LoginCallbackReplayGuard()
    /// Whether this system can say which navigation an action belongs to.
    /// Only tests set it, to stand in for an older system.
    var canIdentifyNavigations: Bool = {
        if #available(macOS 27.0, *) { return true }
        return false
    }()

    /// The navigation the system says an action belongs to, if it says.
    /// Only tests replace it, to stand in for an action the system leaves unnamed.
    var navigationIdentity: (WKNavigationAction) -> AnyObject? = { action in
        if #available(macOS 27.0, *) { return action.mainFrameNavigation }
        return nil
    }

    init(rule: LoginCallbackReplayRule) { self.rule = rule }

    /// Returns `.cancel` when the request has been loaded again here, and
    /// `.allow` for everything else, including the replay itself.
    func policy(for navigationAction: WKNavigationAction, in webView: WKWebView,
                attemptActive: Bool) -> WKNavigationActionPolicy {
        // A request for a new window belongs to its popup, never to this view.
        guard navigationAction.targetFrame?.isMainFrame == true else { return .allow }
        let view = ObjectIdentifier(webView)
        let request = navigationAction.request
        let actionNavigation = canIdentifyNavigations ? navigationIdentity(navigationAction) : nil
        // Where the replay must be identifiable, an action the system does
        // not name goes ahead untouched, whether or not a replay is under
        // way: it is neither replayed nor matched by what it asks for. That
        // covers systems that cannot name navigations at all, and any single
        // action a newer system leaves unnamed.
        if rule.needsIdentifiableReplay, actionNavigation == nil { return .allow }
        let eligible = rule.isEligible(url: request.url, isMainFrame: true,
                                       currentHost: replayGuard.committedHost(for: view),
                                       attemptActive: attemptActive) && rule.accepts(request)
        let fingerprint = LoginCallbackReplayFingerprint(request: request)
        guard replayGuard.verdict(for: view, fingerprint: fingerprint,
                                  actionNavigation: actionNavigation, eligible: eligible) == .replay,
              let fingerprint else { return .allow }
        // Without a navigation to track there is nothing to recognise later,
        // so the original request goes ahead as it would have.
        guard let replayed = webView.load(request) else { return .allow }
        replayGuard.didStartReplay(for: view, navigation: replayed, fingerprint: fingerprint)
        return .cancel
    }

    /// Whether the last call to `policy` for this web view started a replay
    /// that has not yet committed.
    func hasPendingReplay(in webView: WKWebView) -> Bool {
        replayGuard.hasPendingReplay(for: ObjectIdentifier(webView))
    }

    func didStart(_ navigation: WKNavigation?, in webView: WKWebView) {
        replayGuard.navigationStarted(for: ObjectIdentifier(webView), navigation: navigation)
    }

    /// The replay stays tracked: a committed page can still fail to finish.
    func didCommit(_ navigation: WKNavigation?, in webView: WKWebView) {
        replayGuard.didCommit(for: ObjectIdentifier(webView), navigation: navigation, host: webView.url?.host)
    }

    func didFinish(_ navigation: WKNavigation?, in webView: WKWebView) {
        replayGuard.navigationEnded(for: ObjectIdentifier(webView), navigation: navigation)
    }

    /// A page that loads with an error status still finishes normally, so a
    /// callback the server turns down is not a failure here: only a replay
    /// that did not load is.
    func didFail(_ navigation: WKNavigation?, in webView: WKWebView, error: Error) -> Failure {
        let view = ObjectIdentifier(webView)
        // Another navigation has taken over if one was seen starting, or if
        // the web view is still loading after this one has ended.
        let overtaken = replayGuard.isOvertaken(for: view) || webView.isLoading
        let wasReplay = replayGuard.navigationEnded(for: view, navigation: navigation)
        return Failure(wasReplay: wasReplay, overtaken: overtaken,
                       needsRetry: LoginCallbackReplayFailure.needsRetry(isTrackedReplay: wasReplay, error: error,
                                                                         overtaken: overtaken))
    }

    func reset(for webView: WKWebView) { replayGuard.reset(for: ObjectIdentifier(webView)) }

    func resetAll() { replayGuard.resetAll() }
}
