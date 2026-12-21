import AppKit
import WebKit
import XCTest
@testable import AIQuotaKit

@MainActor
final class LoginCallbackReplayTests: XCTestCase {
    private let rule = LoginCallbackReplayRule.codex
    private let callback = URL(string: "https://chatgpt.com/api/auth/callback/openai?code=abc&state=xyz")!

    private final class Token {}
    private var views: [Token] = []

    /// Stands in for a web view; kept alive so identifiers stay distinct.
    private func newView() -> ObjectIdentifier {
        let view = Token()
        views.append(view)
        return ObjectIdentifier(view)
    }

    private func request(_ url: URL, method: String = "GET") -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        return request
    }

    // MARK: - Which navigations are replayed

    func testCallbackFromAnotherHostIsEligible() {
        XCTAssertTrue(rule.isEligible(url: callback, isMainFrame: true,
                                      currentHost: "auth.openai.com", attemptActive: true))
    }

    func testUnrelatedNavigationsAreLeftAlone() {
        let cases: [(String, String?)] = [
            ("https://chatgpt.com/", "auth.openai.com"),                       // another page on the provider
            ("https://chatgpt.com/api/auth/callback/openai/extra", "auth.openai.com"),
            ("https://chatgpt.com/api/auth/callback/google", "accounts.google.com"),
            ("https://auth.openai.com/authorize", "chatgpt.com"),              // leaving the provider
            ("https://appleid.apple.com/auth/authorize", "auth.openai.com"),   // third-party sign-in
            ("https://www.chatgpt.com/api/auth/callback/openai", "auth.openai.com"),
            ("http://chatgpt.com/api/auth/callback/openai", "auth.openai.com"),
        ]
        for (target, current) in cases {
            XCTAssertFalse(rule.isEligible(url: URL(string: target), isMainFrame: true,
                                           currentHost: current, attemptActive: true), target)
        }
    }

    func testSameHostSubframeUnknownOriginAndFinishedAttemptAreLeftAlone() {
        XCTAssertFalse(rule.isEligible(url: callback, isMainFrame: true, currentHost: "chatgpt.com", attemptActive: true))
        XCTAssertFalse(rule.isEligible(url: callback, isMainFrame: true, currentHost: "ChatGPT.com", attemptActive: true))
        XCTAssertFalse(rule.isEligible(url: callback, isMainFrame: false, currentHost: "auth.openai.com", attemptActive: true))
        XCTAssertFalse(rule.isEligible(url: callback, isMainFrame: true, currentHost: nil, attemptActive: true))
        XCTAssertFalse(rule.isEligible(url: callback, isMainFrame: true, currentHost: "", attemptActive: true))
        XCTAssertFalse(rule.isEligible(url: callback, isMainFrame: true, currentHost: "auth.openai.com", attemptActive: false))
        XCTAssertFalse(rule.isEligible(url: nil, isMainFrame: true, currentHost: "auth.openai.com", attemptActive: true))
    }

    func testFingerprintKeepsTheWholeAddressAndMethod() throws {
        let get = try XCTUnwrap(LoginCallbackReplayFingerprint(request: request(callback)))
        let post = try XCTUnwrap(LoginCallbackReplayFingerprint(request: request(callback, method: "post")))
        let otherCode = try XCTUnwrap(LoginCallbackReplayFingerprint(
            request: request(URL(string: "https://chatgpt.com/api/auth/callback/openai?code=other&state=xyz")!)))
        XCTAssertEqual(get.url, callback.absoluteString)
        XCTAssertEqual(post.method, "POST")
        XCTAssertNotEqual(get, post)
        XCTAssertNotEqual(get, otherCode)
    }

    // MARK: - Replay lifecycle

    func testReplayIsRecognisedByNavigationOnEveryHop() throws {
        let replayGuard = LoginCallbackReplayGuard()
        let view = newView()
        let stamp = try XCTUnwrap(LoginCallbackReplayFingerprint(request: request(callback)))
        let original = Token(), replayed = Token()

        XCTAssertEqual(replayGuard.verdict(for: view, fingerprint: stamp, actionNavigation: original, eligible: true), .replay)
        replayGuard.didStartReplay(for: view, navigation: replayed, fingerprint: stamp)

        // The replayed request and its later redirect hops all pass.
        XCTAssertEqual(replayGuard.verdict(for: view, fingerprint: stamp, actionNavigation: replayed, eligible: true), .allow)
        XCTAssertEqual(replayGuard.verdict(for: view, fingerprint: nil, actionNavigation: replayed, eligible: true), .allow)
        XCTAssertTrue(replayGuard.hasPendingReplay(for: view))

        replayGuard.navigationEnded(for: view, navigation: replayed)
        XCTAssertFalse(replayGuard.hasPendingReplay(for: view))
    }

    func testReplayIsRecognisedOnceByFingerprintWhenNavigationIsUnknown() throws {
        let replayGuard = LoginCallbackReplayGuard()
        let view = newView()
        let stamp = try XCTUnwrap(LoginCallbackReplayFingerprint(request: request(callback)))
        let replayed = Token()

        XCTAssertEqual(replayGuard.verdict(for: view, fingerprint: stamp, actionNavigation: nil, eligible: true), .replay)
        replayGuard.didStartReplay(for: view, navigation: replayed, fingerprint: stamp)
        XCTAssertEqual(replayGuard.verdict(for: view, fingerprint: stamp, actionNavigation: nil, eligible: true), .allow)

        // The same request again is a new navigation, not our replay.
        replayGuard.didCommit(for: view, host: "chatgpt.com")
        XCTAssertEqual(replayGuard.verdict(for: view, fingerprint: stamp, actionNavigation: nil, eligible: true), .replay)
    }

    func testCancelledOriginalDoesNotEndTheReplay() throws {
        let replayGuard = LoginCallbackReplayGuard()
        let view = newView()
        let stamp = try XCTUnwrap(LoginCallbackReplayFingerprint(request: request(callback)))
        let original = Token(), replayed = Token()
        replayGuard.didStartReplay(for: view, navigation: replayed, fingerprint: stamp)

        XCTAssertFalse(replayGuard.isReplay(for: view, navigation: original))
        replayGuard.navigationEnded(for: view, navigation: original)
        XCTAssertTrue(replayGuard.hasPendingReplay(for: view))
        XCTAssertTrue(replayGuard.isReplay(for: view, navigation: replayed))
    }

    func testAnotherNavigationSupersedesAStaleReplay() throws {
        let replayGuard = LoginCallbackReplayGuard()
        let view = newView()
        let stamp = try XCTUnwrap(LoginCallbackReplayFingerprint(request: request(callback)))
        let other = try XCTUnwrap(LoginCallbackReplayFingerprint(request: request(URL(string: "https://chatgpt.com/")!)))
        let replayed = Token()
        replayGuard.didStartReplay(for: view, navigation: replayed, fingerprint: stamp)

        XCTAssertEqual(replayGuard.verdict(for: view, fingerprint: other, actionNavigation: Token(), eligible: false), .allow)
        XCTAssertFalse(replayGuard.hasPendingReplay(for: view))
    }

    func testRetryAndPopupTeardownDropPendingState() throws {
        let replayGuard = LoginCallbackReplayGuard()
        let main = newView(), popup = newView()
        let stamp = try XCTUnwrap(LoginCallbackReplayFingerprint(request: request(callback)))
        let first = Token(), second = Token()
        replayGuard.didStartReplay(for: main, navigation: first, fingerprint: stamp)
        replayGuard.didStartReplay(for: popup, navigation: second, fingerprint: stamp)

        replayGuard.reset(for: popup)
        XCTAssertFalse(replayGuard.hasPendingReplay(for: popup))
        XCTAssertTrue(replayGuard.hasPendingReplay(for: main))

        replayGuard.resetAll()
        XCTAssertFalse(replayGuard.hasPendingReplay(for: main))
        // A new attempt starts clean: the old fingerprint is not let through.
        XCTAssertEqual(replayGuard.verdict(for: main, fingerprint: stamp, actionNavigation: nil, eligible: true), .replay)
    }

    func testEachWebViewKeepsItsOwnState() throws {
        let replayGuard = LoginCallbackReplayGuard()
        let main = newView(), popup = newView()
        let stamp = try XCTUnwrap(LoginCallbackReplayFingerprint(request: request(callback)))
        let replayed = Token()
        replayGuard.didStartReplay(for: popup, navigation: replayed, fingerprint: stamp)

        // The popup's replay must not let the same request through elsewhere.
        XCTAssertEqual(replayGuard.verdict(for: main, fingerprint: stamp, actionNavigation: nil, eligible: true), .replay)
    }

    func testAReplayThatNeverCommitsCannotRepeatForever() throws {
        let replayGuard = LoginCallbackReplayGuard()
        let view = newView()
        let stamp = try XCTUnwrap(LoginCallbackReplayFingerprint(request: request(callback)))
        var kept: [Token] = []

        for _ in 0..<LoginCallbackReplayGuard.maximumReplaysBeforeCommit {
            XCTAssertEqual(replayGuard.verdict(for: view, fingerprint: stamp, actionNavigation: Token(), eligible: true), .replay)
            let navigation = Token()
            kept.append(navigation)
            replayGuard.didStartReplay(for: view, navigation: navigation, fingerprint: stamp)
            // The replayed request arrives, but the page never commits.
            _ = replayGuard.verdict(for: view, fingerprint: stamp, actionNavigation: nil, eligible: false)
        }
        XCTAssertEqual(replayGuard.verdict(for: view, fingerprint: stamp, actionNavigation: Token(), eligible: true), .allow)

        replayGuard.didCommit(for: view, host: "chatgpt.com")
        XCTAssertEqual(replayGuard.verdict(for: view, fingerprint: stamp, actionNavigation: Token(), eligible: true), .replay)
    }

    // MARK: - Exactly which address is the callback

    /// Spellings the site treats as the same callback are still kept in the
    /// window. Leaving one alone would let it go to the other app, while
    /// replaying it only loads it here, so equivalents are accepted on purpose.
    func testEquivalentSpellingsOfTheCallbackAreStillReplayed() {
        let spellings = [
            "https://chatgpt.com/api/auth/callback/openai/?code=abc",       // trailing slash
            "https://chatgpt.com/api/auth/callback/open%61i?code=abc",      // percent-encoded letter
            "https://chatgpt.com:443/api/auth/callback/openai?code=abc",    // the default port, written out
            "https://CHATGPT.com/api/auth/callback/openai?code=abc",
        ]
        for spelling in spellings {
            XCTAssertTrue(rule.isEligible(url: URL(string: spelling), isMainFrame: true,
                                          currentHost: "auth.openai.com", attemptActive: true), spelling)
        }
    }

    func testOtherPortsAndCredentialsAreNotTheCallback() {
        let others = [
            "https://chatgpt.com:8443/api/auth/callback/openai?code=abc",
            "https://someone@chatgpt.com/api/auth/callback/openai?code=abc",
            "https://someone:secret@chatgpt.com/api/auth/callback/openai?code=abc",
            "https://chatgpt.com/api/auth/callback/OpenAI?code=abc",        // paths are case-sensitive
            "https://chatgpt.com./api/auth/callback/openai?code=abc",
        ]
        for other in others {
            XCTAssertFalse(rule.isEligible(url: URL(string: other), isMainFrame: true,
                                           currentHost: "auth.openai.com", attemptActive: true), other)
        }
    }

    // MARK: - Where a navigation comes from

    /// During a redirect the web view's own address may already name the
    /// destination, so the origin is the last page that committed.
    func testOriginIsTheLastCommittedHostNotTheProvisionalAddress() {
        let replayGuard = LoginCallbackReplayGuard()
        let view = newView()

        // Nothing has committed: the origin is unknown, so nothing is replayed.
        XCTAssertNil(replayGuard.committedHost(for: view))
        XCTAssertFalse(rule.isEligible(url: callback, isMainFrame: true,
                                       currentHost: replayGuard.committedHost(for: view), attemptActive: true))

        // The sign-in page on another host committed, then redirected (302 or
        // 307) to the callback. The web view may already report chatgpt.com
        // as its address; the committed host still says where this came from.
        replayGuard.didCommit(for: view, host: "Auth.OpenAI.com")
        XCTAssertEqual(replayGuard.committedHost(for: view), "auth.openai.com")
        XCTAssertTrue(rule.isEligible(url: callback, isMainFrame: true,
                                      currentHost: replayGuard.committedHost(for: view), attemptActive: true))

        // Once the provider's own page has committed, its callback is same-site.
        replayGuard.didCommit(for: view, host: "chatgpt.com")
        XCTAssertFalse(rule.isEligible(url: callback, isMainFrame: true,
                                       currentHost: replayGuard.committedHost(for: view), attemptActive: true))

        // A page with no host leaves the origin unknown again.
        replayGuard.didCommit(for: view, host: nil)
        XCTAssertNil(replayGuard.committedHost(for: view))
    }

    func testCommittedHostIsForgottenWithTheWebViewAndTheAttempt() {
        let replayGuard = LoginCallbackReplayGuard()
        let main = newView(), popup = newView()
        replayGuard.didCommit(for: main, host: "auth.openai.com")
        replayGuard.didCommit(for: popup, host: "accounts.google.com")

        replayGuard.reset(for: popup)
        XCTAssertNil(replayGuard.committedHost(for: popup))
        XCTAssertEqual(replayGuard.committedHost(for: main), "auth.openai.com")

        replayGuard.resetAll()
        XCTAssertNil(replayGuard.committedHost(for: main))
    }

    // MARK: - Telling the replay from a new navigation

    func testADifferentNavigationWithTheSameRequestIsANewCallback() throws {
        let replayGuard = LoginCallbackReplayGuard()
        let view = newView()
        let stamp = try XCTUnwrap(LoginCallbackReplayFingerprint(request: request(callback)))
        let replayed = Token(), later = Token()
        replayGuard.didStartReplay(for: view, navigation: replayed, fingerprint: stamp)

        // The system names a different navigation, so the matching address
        // and method must not let it through as our replay.
        XCTAssertEqual(replayGuard.verdict(for: view, fingerprint: stamp, actionNavigation: later, eligible: true), .replay)
        XCTAssertFalse(replayGuard.hasPendingReplay(for: view))
    }

    func testAReplayThatNoLongerExistsIsNotMatchedByItsRequest() throws {
        let replayGuard = LoginCallbackReplayGuard()
        let view = newView()
        let stamp = try XCTUnwrap(LoginCallbackReplayFingerprint(request: request(callback)))
        do {
            let gone = Token()
            replayGuard.didStartReplay(for: view, navigation: gone, fingerprint: stamp)
        }

        // The replayed navigation has been released, so an identical request
        // is a new one, with or without a navigation to compare.
        XCTAssertEqual(replayGuard.verdict(for: view, fingerprint: stamp, actionNavigation: nil, eligible: true), .replay)
        XCTAssertFalse(replayGuard.hasPendingReplay(for: view))
    }

    func testTwoSignInWindowsShareNothing() throws {
        let first = LoginCallbackReplayGuard(), second = LoginCallbackReplayGuard()
        let view = newView()
        let stamp = try XCTUnwrap(LoginCallbackReplayFingerprint(request: request(callback)))
        let replayed = Token()
        first.didStartReplay(for: view, navigation: replayed, fingerprint: stamp)
        first.didCommit(for: view, host: "auth.openai.com")

        XCTAssertFalse(second.hasPendingReplay(for: view))
        XCTAssertFalse(second.isReplay(for: view, navigation: replayed))
        XCTAssertNil(second.committedHost(for: view))
        XCTAssertEqual(second.verdict(for: view, fingerprint: stamp, actionNavigation: nil, eligible: true), .replay)
    }

    // MARK: - When the replay fails

    func testFailureIsStillTheReplaysAfterARedirectWhereNavigationIsUnknown() throws {
        let replayGuard = LoginCallbackReplayGuard()
        let view = newView()
        let stamp = try XCTUnwrap(LoginCallbackReplayFingerprint(request: request(callback)))
        let next = try XCTUnwrap(LoginCallbackReplayFingerprint(request: request(URL(string: "https://chatgpt.com/")!)))
        let original = Token(), replayed = Token()
        replayGuard.didStartReplay(for: view, navigation: replayed, fingerprint: stamp)

        // The replayed request arrives, then redirects. With no navigation to
        // compare, the redirect ends recognition...
        XCTAssertEqual(replayGuard.verdict(for: view, fingerprint: stamp, actionNavigation: nil, eligible: false), .allow)
        XCTAssertEqual(replayGuard.verdict(for: view, fingerprint: next, actionNavigation: nil, eligible: false), .allow)
        XCTAssertFalse(replayGuard.hasPendingReplay(for: view))

        // ...but the replay is still tracked. The cancelled original is not it.
        XCTAssertFalse(replayGuard.navigationEnded(for: view, navigation: original))
        XCTAssertTrue(replayGuard.isReplay(for: view, navigation: replayed))
        XCTAssertTrue(replayGuard.navigationEnded(for: view, navigation: replayed))

        // It is reported once.
        XCTAssertFalse(replayGuard.navigationEnded(for: view, navigation: replayed))
    }

    func testAFailureFromAnEarlierAttemptIsNotThisOnes() throws {
        let replayGuard = LoginCallbackReplayGuard()
        let view = newView()
        let stamp = try XCTUnwrap(LoginCallbackReplayFingerprint(request: request(callback)))
        let earlier = Token(), current = Token()
        replayGuard.didStartReplay(for: view, navigation: earlier, fingerprint: stamp)

        // Try another account starts over.
        replayGuard.resetAll()
        XCTAssertFalse(replayGuard.navigationEnded(for: view, navigation: earlier))

        // A newer replay in the same window replaces the one it overtook.
        replayGuard.didStartReplay(for: view, navigation: earlier, fingerprint: stamp)
        replayGuard.didStartReplay(for: view, navigation: current, fingerprint: stamp)
        XCTAssertFalse(replayGuard.navigationEnded(for: view, navigation: earlier))
        XCTAssertTrue(replayGuard.navigationEnded(for: view, navigation: current))
    }

    func testOnlyTheReplaysOwnFailureOffersToStartAgain() {
        let offline = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        let cancelled = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
        let interrupted = NSError(domain: "WebKitErrorDomain", code: 102)

        for overtaken in [false, true] {
            XCTAssertTrue(LoginCallbackReplayFailure.needsRetry(isTrackedReplay: true, error: offline, overtaken: overtaken))
            XCTAssertTrue(LoginCallbackReplayFailure.needsRetry(isTrackedReplay: true, error: interrupted, overtaken: overtaken))
            // Any other navigation, whatever its error, including the cancelled original.
            for error in [offline, cancelled, interrupted] {
                XCTAssertFalse(LoginCallbackReplayFailure.needsRetry(isTrackedReplay: false, error: error, overtaken: overtaken))
            }
        }
        // Cancelled because another navigation took over: that one reports for itself.
        XCTAssertFalse(LoginCallbackReplayFailure.needsRetry(isTrackedReplay: true, error: cancelled, overtaken: true))
        // Cancelled with nothing else under way: the sign-in has simply stopped.
        XCTAssertTrue(LoginCallbackReplayFailure.needsRetry(isTrackedReplay: true, error: cancelled, overtaken: false))

        let feedback = CodexLoginFeedback.callbackFailed
        XCTAssertFalse(feedback.title.isEmpty)
        XCTAssertFalse(feedback.message.isEmpty)
        XCTAssertFalse(feedback.retryTitle.isEmpty)
        XCTAssertNotEqual(feedback.retryTitle, CodexLoginFeedback.verificationFailed.retryTitle)
    }

    /// A page can commit and still fail to finish loading.
    func testAReplayThatFailsAfterCommittingIsStillTheReplay() throws {
        let replayGuard = LoginCallbackReplayGuard()
        let view = newView()
        let stamp = try XCTUnwrap(LoginCallbackReplayFingerprint(request: request(callback)))
        let replayed = Token()
        replayGuard.didStartReplay(for: view, navigation: replayed, fingerprint: stamp)
        replayGuard.navigationStarted(for: view, navigation: replayed)

        replayGuard.didCommit(for: view, navigation: replayed, host: "chatgpt.com")

        // Committing ends recognition, records the page and allows replays again...
        XCTAssertFalse(replayGuard.hasPendingReplay(for: view))
        XCTAssertEqual(replayGuard.committedHost(for: view), "chatgpt.com")
        // ...but the replay is still tracked, so its late failure is its own.
        XCTAssertTrue(replayGuard.isReplay(for: view, navigation: replayed))
        XCTAssertFalse(replayGuard.isOvertaken(for: view))
        XCTAssertTrue(replayGuard.navigationEnded(for: view, navigation: replayed))
        XCTAssertFalse(replayGuard.navigationEnded(for: view, navigation: replayed))
    }

    func testAReplayThatFinishesIsNoLongerTracked() throws {
        let replayGuard = LoginCallbackReplayGuard()
        let view = newView()
        let stamp = try XCTUnwrap(LoginCallbackReplayFingerprint(request: request(callback)))
        let replayed = Token()
        replayGuard.didStartReplay(for: view, navigation: replayed, fingerprint: stamp)
        replayGuard.didCommit(for: view, navigation: replayed, host: "chatgpt.com")

        // Finishing ends it; a stray failure for it afterwards is nothing.
        XCTAssertTrue(replayGuard.navigationEnded(for: view, navigation: replayed))
        XCTAssertFalse(replayGuard.isReplay(for: view, navigation: replayed))
    }

    func testAnotherNavigationStartingOrCommittingOvertakesTheReplay() throws {
        let replayGuard = LoginCallbackReplayGuard()
        let view = newView()
        let stamp = try XCTUnwrap(LoginCallbackReplayFingerprint(request: request(callback)))
        let replayed = Token(), other = Token()
        replayGuard.didStartReplay(for: view, navigation: replayed, fingerprint: stamp)

        // The replay's own start and redirects are not something else taking over.
        replayGuard.navigationStarted(for: view, navigation: replayed)
        XCTAssertFalse(replayGuard.isOvertaken(for: view))

        // Another navigation starting is. The replay is still tracked, and
        // its cancellation can now be told from the sign-in stopping.
        replayGuard.navigationStarted(for: view, navigation: other)
        XCTAssertTrue(replayGuard.isOvertaken(for: view))
        XCTAssertTrue(replayGuard.isReplay(for: view, navigation: replayed))

        // Once the other navigation commits, the replay is gone for good.
        replayGuard.didCommit(for: view, navigation: other, host: "chatgpt.com")
        XCTAssertFalse(replayGuard.isReplay(for: view, navigation: replayed))
        XCTAssertFalse(replayGuard.navigationEnded(for: view, navigation: replayed))
        XCTAssertFalse(replayGuard.isOvertaken(for: view))
    }

    func testALateFailureCannotReachTheNextAttempt() throws {
        let replayGuard = LoginCallbackReplayGuard()
        let view = newView()
        let stamp = try XCTUnwrap(LoginCallbackReplayFingerprint(request: request(callback)))
        let earlier = Token()
        replayGuard.didStartReplay(for: view, navigation: earlier, fingerprint: stamp)
        replayGuard.didCommit(for: view, navigation: earlier, host: "chatgpt.com")

        // Starting over, or the web view going away, forgets the committed replay.
        replayGuard.resetAll()
        XCTAssertFalse(replayGuard.navigationEnded(for: view, navigation: earlier))

        replayGuard.didStartReplay(for: view, navigation: earlier, fingerprint: stamp)
        replayGuard.didCommit(for: view, navigation: earlier, host: "chatgpt.com")
        replayGuard.reset(for: view)
        XCTAssertFalse(replayGuard.navigationEnded(for: view, navigation: earlier))
    }

    func testAfterTheLimitAFailedReplayCanStillBeReportedAndACommitRecovers() throws {
        let replayGuard = LoginCallbackReplayGuard()
        let view = newView()
        let stamp = try XCTUnwrap(LoginCallbackReplayFingerprint(request: request(callback)))
        var kept: [Token] = []
        for _ in 0..<LoginCallbackReplayGuard.maximumReplaysBeforeCommit {
            let navigation = Token()
            kept.append(navigation)
            replayGuard.didStartReplay(for: view, navigation: navigation, fingerprint: stamp)
        }
        let last = try XCTUnwrap(kept.last)

        // No further replay: the next callback is left to load as it would have.
        XCTAssertEqual(replayGuard.verdict(for: view, fingerprint: stamp, actionNavigation: Token(), eligible: true), .allow)
        // The last replay's failure is still its own.
        XCTAssertTrue(replayGuard.navigationEnded(for: view, navigation: last))

        // A page committing, here or after starting over, allows replays again.
        replayGuard.didCommit(for: view, host: "auth.openai.com")
        XCTAssertEqual(replayGuard.verdict(for: view, fingerprint: stamp, actionNavigation: Token(), eligible: true), .replay)
    }

    // MARK: - Popup windows

    private final class Delegate: NSObject, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
        var closes = 0
        func windowWillClose(_ notification: Notification) { closes += 1 }
    }

    private func makePopup(_ delegate: Delegate) -> WKWebView {
        let popup = WKWebView(frame: .init(x: 0, y: 0, width: 200, height: 200), configuration: WKWebViewConfiguration())
        popup.navigationDelegate = delegate
        popup.uiDelegate = delegate
        return popup
    }

    /// The close button ends in `NSWindow.close()`, which is what this calls.
    func testClosingAPopupWindowTearsItDownOnce() throws {
        let popups = LoginPopupWindows()
        let replayGuard = LoginCallbackReplayGuard()
        let delegate = Delegate()
        let popup = makePopup(delegate)
        let view = ObjectIdentifier(popup)
        let stamp = try XCTUnwrap(LoginCallbackReplayFingerprint(request: request(callback)))
        let replayed = Token()
        var tornDown = 0
        popups.onTearDown = { closed in
            tornDown += 1
            replayGuard.reset(for: ObjectIdentifier(closed))
        }
        let window = popups.host(popup, title: "Sign in", show: false)
        replayGuard.didCommit(for: view, host: "accounts.google.com")
        replayGuard.didStartReplay(for: view, navigation: replayed, fingerprint: stamp)

        window.close()

        XCTAssertEqual(tornDown, 1)
        XCTAssertEqual(popups.count, 0)
        XCTAssertFalse(popups.contains(popup))
        XCTAssertNil(popup.navigationDelegate)
        XCTAssertNil(popup.uiDelegate)
        XCTAssertNil(window.delegate)
        XCTAssertFalse(replayGuard.hasPendingReplay(for: view))
        XCTAssertFalse(replayGuard.isReplay(for: view, navigation: replayed))
        XCTAssertNil(replayGuard.committedHost(for: view))

        // The page closing it afterwards, or the sign-in ending, changes nothing.
        popups.close(hosting: popup)
        popups.closeAll()
        window.close()
        XCTAssertEqual(tornDown, 1)
    }

    func testThePageClosingItsPopupAndTheSignInEndingTearDownOnceEach() {
        let popups = LoginPopupWindows()
        let delegate = Delegate()
        let first = makePopup(delegate), second = makePopup(delegate)
        var tornDown: [ObjectIdentifier] = []
        popups.onTearDown = { tornDown.append(ObjectIdentifier($0)) }
        let firstWindow = popups.host(first, title: "Sign in", show: false)
        let secondWindow = popups.host(second, title: "Sign in", show: false)
        firstWindow.orderFront(nil)
        secondWindow.orderFront(nil)

        popups.close(hosting: first)
        XCTAssertEqual(tornDown, [ObjectIdentifier(first)])
        XCTAssertFalse(firstWindow.isVisible)
        XCTAssertNil(first.navigationDelegate)
        XCTAssertTrue(popups.contains(second))
        XCTAssertNotNil(second.navigationDelegate)

        popups.closeAll()
        XCTAssertEqual(tornDown, [ObjectIdentifier(first), ObjectIdentifier(second)])
        XCTAssertFalse(secondWindow.isVisible)
        XCTAssertEqual(popups.count, 0)

        popups.close(hosting: first)
        popups.closeAll()
        XCTAssertEqual(tornDown.count, 2)
    }

    func testClosingAPopupLeavesTheSignInWindowAlone() {
        let popups = LoginPopupWindows()
        let delegate = Delegate(), signInDelegate = Delegate()
        let signIn = NSWindow(contentRect: .init(x: 0, y: 0, width: 200, height: 200),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        signIn.isReleasedWhenClosed = false
        signIn.delegate = signInDelegate
        signIn.orderFront(nil)
        let popup = makePopup(delegate)
        let window = popups.host(popup, title: "Sign in", show: false)

        window.close()

        XCTAssertEqual(signInDelegate.closes, 0)
        XCTAssertTrue(signIn.isVisible)
        signIn.delegate = nil
        signIn.close()
    }
    // MARK: - Claude: Sign in with Apple posts its callback

    private let claudeRule = LoginCallbackReplayRule.claude
    private let claudeCallback = URL(string: "https://claude.ai/api/auth/apple/callback")!

    private func formPost(_ url: URL, body: String? = "code=abc&state=xyz") -> URLRequest {
        var post = request(url, method: "POST")
        post.httpBody = body.map { Data($0.utf8) }
        post.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        return post
    }

    func testClaudeAppleCallbackFromApplesPageIsEligible() {
        XCTAssertTrue(claudeRule.isEligible(url: claudeCallback, isMainFrame: true,
                                            currentHost: "appleid.apple.com", attemptActive: true))
        // Equivalent spellings of the same path still count.
        XCTAssertTrue(claudeRule.isEligible(url: URL(string: "https://CLAUDE.AI:443/api/auth/apple/callback"),
                                            isMainFrame: true, currentHost: "appleid.apple.com", attemptActive: true))
    }

    func testClaudeRuleLeavesEverythingElseAlone() {
        let cases: [(String, String?, Bool, Bool)] = [
            ("https://claude.ai/api/auth/apple/callback", "claude.ai", true, true),          // already on Claude
            ("https://claude.ai/api/auth/apple/callback", nil, true, true),                  // nothing committed yet
            ("https://claude.ai/api/auth/apple/callback", "appleid.apple.com", false, true), // not the main frame
            ("https://claude.ai/api/auth/apple/callback", "appleid.apple.com", true, false), // sign-in is over
            ("https://claude.ai/api/auth/apple/callback/extra", "appleid.apple.com", true, true),
            ("https://claude.ai/api/auth/google/callback", "accounts.google.com", true, true), // not evidenced
            ("https://claude.ai/magic-link", "mail.example.com", true, true),
            ("https://claude.ai/login", "appleid.apple.com", true, true),
            ("http://claude.ai/api/auth/apple/callback", "appleid.apple.com", true, true),
            ("https://claude.ai:8443/api/auth/apple/callback", "appleid.apple.com", true, true),
            ("https://user:secret@claude.ai/api/auth/apple/callback", "appleid.apple.com", true, true),
            ("https://claude.ai.example.com/api/auth/apple/callback", "appleid.apple.com", true, true),
            ("https://chatgpt.com/api/auth/callback/openai", "auth.openai.com", true, true),  // the other provider's
        ]
        for (address, from, mainFrame, active) in cases {
            XCTAssertFalse(claudeRule.isEligible(url: URL(string: address), isMainFrame: mainFrame,
                                                 currentHost: from, attemptActive: active), address)
        }
        // And the ChatGPT rule does not pick up Claude's callback.
        XCTAssertFalse(rule.isEligible(url: claudeCallback, isMainFrame: true,
                                       currentHost: "appleid.apple.com", attemptActive: true))
    }

    func testARuleCanHoldSeveralExactPaths() {
        let several = LoginCallbackReplayRule(host: "example.com", paths: ["/one/callback", "/two/callback"])
        for path in ["/one/callback", "/two/callback"] {
            XCTAssertTrue(several.isEligible(url: URL(string: "https://example.com" + path), isMainFrame: true,
                                             currentHost: "login.example.org", attemptActive: true))
        }
        XCTAssertFalse(several.isEligible(url: URL(string: "https://example.com/three/callback"), isMainFrame: true,
                                          currentHost: "login.example.org", attemptActive: true))
        XCTAssertEqual(LoginCallbackReplayRule.codex.paths, ["/api/auth/callback/openai"])
    }

    func testClaudeOnlyReplaysAPostWhoseBodyIsInHand() throws {
        XCTAssertTrue(claudeRule.accepts(formPost(claudeCallback)))
        // The system did not hand the form over: loading it again would post nothing.
        XCTAssertFalse(claudeRule.accepts(formPost(claudeCallback, body: nil)))
        XCTAssertFalse(claudeRule.accepts(formPost(claudeCallback, body: "")))
        // A body that can only be read as a stream may not be readable twice.
        var streamed = formPost(claudeCallback, body: nil)
        streamed.httpBodyStream = InputStream(data: Data("code=abc".utf8))
        XCTAssertFalse(claudeRule.accepts(streamed))
        // The callback is a post; anything else to that address is not it.
        XCTAssertFalse(claudeRule.accepts(request(claudeCallback)))
        XCTAssertFalse(claudeRule.accepts(request(claudeCallback, method: "HEAD")))
        XCTAssertFalse(claudeRule.accepts(URLRequest(url: claudeCallback)))
        // ChatGPT's callback is a redirect and is unchanged.
        XCTAssertTrue(rule.accepts(request(callback)))
        XCTAssertEqual(rule.request, .any)
        XCTAssertFalse(rule.needsIdentifiableReplay)
        XCTAssertTrue(claudeRule.needsIdentifiableReplay)
    }

    /// The replayed post is let through once and never replayed again, and a
    /// GET to the same address is not mistaken for it.
    func testAPostedCallbackIsReplayedOnceAndRecognisedByMethod() throws {
        let replayGuard = LoginCallbackReplayGuard()
        let view = newView()
        let post = formPost(claudeCallback)
        let stamp = try XCTUnwrap(LoginCallbackReplayFingerprint(request: post))
        XCTAssertEqual(stamp.method, "POST")

        XCTAssertEqual(replayGuard.verdict(for: view, fingerprint: stamp, actionNavigation: nil, eligible: true), .replay)
        let replayed = Token()
        replayGuard.didStartReplay(for: view, navigation: replayed, fingerprint: stamp)

        // Where the system cannot name the navigation, a GET to the same address is something else.
        let get = try XCTUnwrap(LoginCallbackReplayFingerprint(request: request(claudeCallback)))
        XCTAssertNotEqual(get, stamp)

        // Our own replay arrives and passes; it commits on Claude, so nothing is eligible after.
        XCTAssertEqual(replayGuard.verdict(for: view, fingerprint: stamp, actionNavigation: nil, eligible: true), .allow)
        replayGuard.didCommit(for: view, navigation: replayed, host: "claude.ai")
        XCTAssertFalse(claudeRule.isEligible(url: claudeCallback, isMainFrame: true,
                                             currentHost: replayGuard.committedHost(for: view), attemptActive: true))
        XCTAssertTrue(replayGuard.navigationEnded(for: view, navigation: replayed))
    }
    /// Two posts to the callback with different forms look the same by
    /// address and method, which is why Claude's callback is never
    /// recognised that way: only the navigation the system names is ours.
    func testTwoPostsWithDifferentFormsAreToldApartOnlyByTheirNavigation() throws {
        let ours = try XCTUnwrap(LoginCallbackReplayFingerprint(request: formPost(claudeCallback, body: "code=first")))
        let other = try XCTUnwrap(LoginCallbackReplayFingerprint(request: formPost(claudeCallback, body: "code=second")))
        XCTAssertEqual(ours, other, "the fingerprint cannot see the form")

        let replayGuard = LoginCallbackReplayGuard()
        let view = newView()
        let replayed = Token(), someoneElses = Token()
        replayGuard.didStartReplay(for: view, navigation: replayed, fingerprint: ours)

        // A different post arrives while ours is pending: it is not let
        // through as the replay, and ours is still recognised afterwards
        // only if it is the one the system names.
        XCTAssertEqual(replayGuard.verdict(for: view, fingerprint: other, actionNavigation: someoneElses, eligible: false), .allow)
        XCTAssertFalse(replayGuard.hasPendingReplay(for: view), "the other post replaced ours; nothing is waiting to be matched")
        XCTAssertEqual(replayGuard.verdict(for: view, fingerprint: other, actionNavigation: someoneElses, eligible: true), .replay)

        // And with ours pending, the system naming it is what lets it pass.
        replayGuard.didStartReplay(for: view, navigation: replayed, fingerprint: ours)
        XCTAssertEqual(replayGuard.verdict(for: view, fingerprint: ours, actionNavigation: replayed, eligible: true), .allow)
    }
}
