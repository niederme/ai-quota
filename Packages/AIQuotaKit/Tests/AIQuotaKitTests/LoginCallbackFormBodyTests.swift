import WebKit
import XCTest
@testable import AIQuotaKit

/// Replaying Claude's Sign in with Apple callback depends on the system
/// handing the posted form to the navigation delegate. Nothing is sent
/// anywhere: the navigation is cancelled as soon as it has been looked at.
@MainActor
final class LoginCallbackFormBodyTests: XCTestCase {
    private final class Catcher: NSObject, WKNavigationDelegate {
        var caught: ((URLRequest) -> Void)?

        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard navigationAction.request.httpMethod == "POST" else { return .allow }
            caught?(navigationAction.request)
            return .cancel
        }
    }

    func testAPostedFormReachesTheNavigationDelegateWithItsBody() async throws {
        let webView = WKWebView(frame: .init(x: 0, y: 0, width: 200, height: 200))
        let catcher = Catcher()
        webView.navigationDelegate = catcher
        let posted = expectation(description: "form posted")
        var request: URLRequest?
        catcher.caught = { request = $0; posted.fulfill() }

        let page = """
        <form id="f" method="post" action="https://callback.invalid/api/auth/apple/callback">
        <input name="code" value="abc"><input name="state" value="xyz"></form>
        <script>document.getElementById('f').submit()</script>
        """
        webView.loadHTMLString(page, baseURL: URL(string: "https://signin.invalid/"))
        await fulfillment(of: [posted], timeout: 10)

        let caught = try XCTUnwrap(request)
        XCTAssertEqual(caught.url?.path, "/api/auth/apple/callback")
        XCTAssertTrue(LoginCallbackReplayRule.carriesItsBody(caught),
                      "the system did not hand over the posted form, so this callback would not be replayed here")
        let body = try XCTUnwrap(caught.httpBody.flatMap { String(data: $0, encoding: .utf8) })
        XCTAssertEqual(body, "code=abc&state=xyz")
        XCTAssertEqual(caught.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
    }
}
