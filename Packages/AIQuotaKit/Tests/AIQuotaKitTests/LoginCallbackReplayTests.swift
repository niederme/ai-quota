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
        replayGuard.didCommit(for: view)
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

        replayGuard.didCommit(for: view)
        XCTAssertEqual(replayGuard.verdict(for: view, fingerprint: stamp, actionNavigation: Token(), eligible: true), .replay)
    }
}
