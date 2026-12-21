import Network
import WebKit
import XCTest
@testable import AIQuotaKit

/// A plain HTTP listener on this machine's loopback interface. It is reached
/// as both `localhost` and `127.0.0.1`, which are different sites to a web
/// view, so one listener stands in for the sign-in provider and the callback
/// host. Nothing leaves the machine.
private final class LoopbackServer: @unchecked Sendable {
    struct Request: Sendable {
        let method: String
        let path: String
        let headers: [String: String]   // lower-cased names
        let body: Data
    }

    struct Response: Sendable {
        var status = "200 OK"
        var headers: [String] = []
        var body = ""
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "loopback-server")
    private let lock = NSLock()
    private var received: [Request] = []
    /// Returning nil drops the connection without an answer.
    private let respond: @Sendable (Request, Int) -> Response?
    private(set) var port = 0

    var requests: [Request] { lock.withLock { received } }
    func requests(_ method: String, _ path: String) -> [Request] {
        requests.filter { $0.method == method && $0.path == path }
    }

    init(respond: @escaping @Sendable (Request, Int) -> Response?) throws {
        self.respond = respond
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters, on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
            if case .failed = state { ready.signal() }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.read(connection, buffer: Data())
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
        port = Int(listener.port?.rawValue ?? 0)
    }

    func stop() { listener.cancel() }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = Self.parse(buffer) {
                self.lock.withLock { self.received.append(request) }
                guard let response = self.respond(request, self.port) else { connection.cancel(); return }
                let body = Data(response.body.utf8)
                var head = "HTTP/1.1 \(response.status)\r\nContent-Type: text/html; charset=utf-8\r\n"
                head += "Content-Length: \(body.count)\r\nConnection: close\r\n"
                for header in response.headers { head += header + "\r\n" }
                head += "\r\n"
                connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                self.read(connection, buffer: buffer)
            }
        }
    }

    private static func parse(_ data: Data) -> Request? {
        guard let headEnd = data.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: data[data.startIndex..<headEnd.lowerBound], encoding: .utf8) else { return nil }
        var lines = head.components(separatedBy: "\r\n")
        let start = lines.removeFirst().split(separator: " ")
        guard start.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let body = data[headEnd.upperBound...]
        guard body.count >= length else { return nil }
        return Request(method: String(start[0]), path: String(start[1]), headers: headers, body: Data(body.prefix(length)))
    }
}

/// Runs a real web view through the same decision code the Claude sign-in
/// window uses, against a sign-in page on one loopback site that posts a
/// form to a callback on another, and looks at what the callback receives.
@MainActor
final class LoginCallbackReplayFixtureTests: XCTestCase {
    /// Forwards what a navigation delegate hears to the replayer, exactly as
    /// the sign-in window does, and keeps count.
    private final class Driver: NSObject, WKNavigationDelegate {
        let replayer: LoginCallbackReplayer?
        var replays = 0
        var failures: [LoginCallbackReplayer.Failure] = []
        var finishedPaths: [String] = []
        /// For each posted form the delegate was asked about: whether the system named its navigation.
        var postsNamedBySystem: [Bool] = []

        init(replayer: LoginCallbackReplayer?) { self.replayer = replayer }

        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            if navigationAction.request.httpMethod == "POST", #available(macOS 27.0, *) {
                postsNamedBySystem.append(navigationAction.mainFrameNavigation != nil)
            }
            guard let replayer else { return .allow }
            let policy = replayer.policy(for: navigationAction, in: webView, attemptActive: true)
            if policy == .cancel { replays += 1 }
            return policy
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            replayer?.didStart(navigation, in: webView)
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            replayer?.didCommit(navigation, in: webView)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            replayer?.didFinish(navigation, in: webView)
            finishedPaths.append(webView.url?.path ?? "")
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if let replayer { failures.append(replayer.didFail(navigation, in: webView, error: error)) }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if let replayer { failures.append(replayer.didFail(navigation, in: webView, error: error)) }
        }
    }

    private static let formBody = "code=abc&state=xyz"

    /// `/prime` sets cookies on the callback site, `/signin` posts the form,
    /// `/signin-twice` posts two forms with different codes, `/callback` answers.
    private func makeServer(dropCallback: Bool = false) throws -> LoopbackServer {
        try LoopbackServer { request, port in
            switch (request.method, request.path) {
            case ("GET", "/prime"):
                return .init(headers: ["Set-Cookie: plain=1; Path=/",
                                       "Set-Cookie: lax=1; Path=/; SameSite=Lax",
                                       "Set-Cookie: strict=1; Path=/; SameSite=Strict"], body: "primed")
            case ("GET", "/signin"):
                return .init(body: """
                <form id="f" method="post" action="http://127.0.0.1:\(port)/callback">
                <input name="code" value="abc"><input name="state" value="xyz"></form>
                <script>document.getElementById('f').submit()</script>
                """)
            case ("GET", "/signin-twice"):
                return .init(body: """
                <form id="a" method="post" action="http://127.0.0.1:\(port)/callback"><input name="code" value="first"></form>
                <form id="b" method="post" action="http://127.0.0.1:\(port)/callback"><input name="code" value="second"></form>
                <script>document.getElementById('a').submit();
                setTimeout(function () { document.getElementById('b').submit() }, 0)</script>
                """)
            case ("POST", "/callback"):
                return dropCallback ? nil : .init(body: "done")
            default:
                return .init(status: "404 Not Found", body: "")
            }
        }
    }

    private func rule(port: Int) -> LoginCallbackReplayRule {
        LoginCallbackReplayRule(host: "127.0.0.1", paths: ["/callback"], request: .postWithBufferedBody,
                                needsIdentifiableReplay: true, scheme: "http", port: port)
    }

    private func makeWebView(_ driver: Driver) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .init(x: 0, y: 0, width: 200, height: 200), configuration: configuration)
        webView.navigationDelegate = driver
        return webView
    }

    private func wait(_ what: String, timeout: TimeInterval = 15, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return XCTFail("timed out waiting for \(what)") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// Visits the callback site once so it has cookies, then opens the
    /// sign-in page on the other site, which posts the form.
    private func signIn(_ webView: WKWebView, _ driver: Driver, port: Int, page: String = "/signin") async throws {
        webView.load(URLRequest(url: URL(string: "http://127.0.0.1:\(port)/prime")!))
        try await wait("the callback site to load") { driver.finishedPaths.contains("/prime") }
        webView.load(URLRequest(url: URL(string: "http://localhost:\(port)\(page)")!))
    }

    private func settle() async throws { try await Task.sleep(nanoseconds: 400_000_000) }

    private func cookieNames(_ request: LoopbackServer.Request) -> Set<String> {
        Set((request.headers["cookie"] ?? "").split(separator: ";").compactMap {
            $0.split(separator: "=").first.map { $0.trimmingCharacters(in: .whitespaces) }
        })
    }

    // MARK: - What reaches the server

    func testTheCallbackIsPostedExactlyOnceWithItsFormIntact() async throws {
        guard #available(macOS 27.0, *) else { throw XCTSkip("the system cannot name navigations here") }
        let server = try makeServer()
        defer { server.stop() }
        let driver = Driver(replayer: LoginCallbackReplayer(rule: rule(port: server.port)))
        let webView = makeWebView(driver)

        try await signIn(webView, driver, port: server.port)
        try await wait("the callback page") { driver.finishedPaths.contains("/callback") }
        try await settle()

        // The window loaded the callback itself, once, and the original was never sent.
        XCTAssertEqual(driver.replays, 1)
        let posts = server.requests("POST", "/callback")
        XCTAssertEqual(posts.count, 1, "the callback must reach the server exactly once")
        let post = try XCTUnwrap(posts.first)
        XCTAssertEqual(String(data: post.body, encoding: .utf8), Self.formBody)
        XCTAssertEqual(post.headers["content-type"], "application/x-www-form-urlencoded")
        XCTAssertEqual(post.headers["content-length"], String(Self.formBody.utf8.count))
        // The system named both the page's own post and the one loaded in its
        // place, so the replay was recognised as itself and not by its address.
        XCTAssertEqual(driver.postsNamedBySystem, [true, true])
        XCTAssertTrue(driver.failures.filter(\.wasReplay).isEmpty)
        XCTAssertEqual(webView.url?.path, "/callback")
    }

    /// What the page's own post carries and what the replayed one carries,
    /// side by side. The form is the same; the browser context is not.
    func testWhatTheReplayedPostCarriesComparedWithThePagesOwn() async throws {
        guard #available(macOS 27.0, *) else { throw XCTSkip("the system cannot name navigations here") }
        let server = try makeServer()
        defer { server.stop() }

        let plainDriver = Driver(replayer: nil)
        let plainView = makeWebView(plainDriver)
        try await signIn(plainView, plainDriver, port: server.port)
        try await wait("the page's own post") { plainDriver.finishedPaths.contains("/callback") }
        let original = try XCTUnwrap(server.requests("POST", "/callback").first)

        let driver = Driver(replayer: LoginCallbackReplayer(rule: rule(port: server.port)))
        let webView = makeWebView(driver)
        try await signIn(webView, driver, port: server.port)
        try await wait("the replayed post") { driver.finishedPaths.contains("/callback") }
        try await settle()
        let posts = server.requests("POST", "/callback")
        XCTAssertEqual(posts.count, 2, "one from each web view")
        let replayed = try XCTUnwrap(posts.last)

        XCTAssertEqual(replayed.body, original.body)
        XCTAssertEqual(replayed.headers["content-type"], original.headers["content-type"])
        for name in ["origin", "referer"] {
            print("FIXTURE \(name): page=\(original.headers[name] ?? "<none>") replay=\(replayed.headers[name] ?? "<none>")")
        }
        print("FIXTURE cookies: page=\(cookieNames(original).sorted()) replay=\(cookieNames(replayed).sorted())")
        XCTAssertEqual(replayed.headers["origin"], original.headers["origin"], "Origin differs between the two")
        XCTAssertEqual(replayed.headers["referer"], original.headers["referer"], "Referer differs between the two")
        XCTAssertEqual(cookieNames(replayed), cookieNames(original), "the cookies sent differ between the two")
    }

    // MARK: - Where the replay cannot be told apart

    func testWithoutNamedNavigationsTheCallbackIsLeftOnItsOriginalPath() async throws {
        let server = try makeServer()
        defer { server.stop() }
        let replayer = LoginCallbackReplayer(rule: rule(port: server.port))
        replayer.canIdentifyNavigations = false   // as on macOS 15 and 26
        let driver = Driver(replayer: replayer)
        let webView = makeWebView(driver)

        try await signIn(webView, driver, port: server.port)
        try await wait("the callback page") { driver.finishedPaths.contains("/callback") }
        try await settle()

        XCTAssertEqual(driver.replays, 0)
        let posts = server.requests("POST", "/callback")
        XCTAssertEqual(posts.count, 1)
        XCTAssertEqual(posts.first.flatMap { String(data: $0.body, encoding: .utf8) }, Self.formBody)
    }

    /// On a system that can name navigations, an action it leaves unnamed is
    /// not replayed even when no replay is under way: there would be no way
    /// to recognise the replacement as ours.
    func testAnUnnamedActionIsNeverReplayedEvenWithNothingPending() async throws {
        guard #available(macOS 27.0, *) else { throw XCTSkip("the system cannot name navigations here") }
        let server = try makeServer()
        defer { server.stop() }
        let replayer = LoginCallbackReplayer(rule: rule(port: server.port))
        XCTAssertTrue(replayer.canIdentifyNavigations)
        replayer.navigationIdentity = { _ in nil }   // the system names nothing
        let driver = Driver(replayer: replayer)
        let webView = makeWebView(driver)

        try await signIn(webView, driver, port: server.port)
        try await wait("the callback page") { driver.finishedPaths.contains("/callback") }
        try await settle()

        XCTAssertEqual(driver.replays, 0)
        XCTAssertFalse(replayer.hasPendingReplay(in: webView))
        let posts = server.requests("POST", "/callback")
        XCTAssertEqual(posts.count, 1, "the page's own post, and nothing else")
        XCTAssertEqual(posts.first.flatMap { String(data: $0.body, encoding: .utf8) }, Self.formBody)
    }

    /// A page that posts two forms with different codes, one right after the
    /// other. The guarantee here is the narrower one: each submission reaches
    /// the server at most once, so no code is ever sent twice. It is not that
    /// only one of the two arrives. A page that submits twice can have both
    /// reach the server with or without this window's help, depending on how
    /// far the first had got when the second replaced it; which of them the
    /// web view goes on to show is likewise the system's choice.
    func testTwoPostsWithDifferentCodesAreEachSentAtMostOnce() async throws {
        guard #available(macOS 27.0, *) else { throw XCTSkip("the system cannot name navigations here") }
        let server = try makeServer()
        defer { server.stop() }
        let driver = Driver(replayer: LoginCallbackReplayer(rule: rule(port: server.port)))
        let webView = makeWebView(driver)

        try await signIn(webView, driver, port: server.port, page: "/signin-twice")
        try await wait("the callback page") { driver.finishedPaths.contains("/callback") }
        try await settle()

        let bodies = server.requests("POST", "/callback").compactMap { String(data: $0.body, encoding: .utf8) }
        XCTAssertFalse(bodies.isEmpty)
        XCTAssertLessThanOrEqual(bodies.count, 2, "never more arrivals than submissions")
        XCTAssertLessThanOrEqual(bodies.filter { $0 == "code=first" }.count, 1)
        XCTAssertLessThanOrEqual(bodies.filter { $0 == "code=second" }.count, 1)
        XCTAssertEqual(driver.finishedPaths.filter { $0 == "/callback" }.count, 1)
        XCTAssertLessThanOrEqual(driver.replays, LoginCallbackReplayGuard.maximumReplaysBeforeCommit)
        XCTAssertTrue(driver.failures.filter(\.needsRetry).isEmpty)
        // Every post the delegate was asked about was named by the system.
        XCTAssertFalse(driver.postsNamedBySystem.contains(false))
    }

    // MARK: - A replay that does not load

    func testAReplayThatDoesNotLoadAsksForARetry() async throws {
        guard #available(macOS 27.0, *) else { throw XCTSkip("the system cannot name navigations here") }
        let server = try makeServer(dropCallback: true)
        defer { server.stop() }
        let driver = Driver(replayer: LoginCallbackReplayer(rule: rule(port: server.port)))
        let webView = makeWebView(driver)

        try await signIn(webView, driver, port: server.port)
        try await wait("the replay to fail") { driver.failures.contains(where: \.wasReplay) }

        let failure = try XCTUnwrap(driver.failures.first(where: \.wasReplay))
        XCTAssertTrue(failure.needsRetry)
        XCTAssertFalse(failure.overtaken)
        XCTAssertEqual(driver.replays, 1)
        // The cancelled original reported its own cancellation and was not taken for the replay.
        XCTAssertFalse(driver.failures.contains { !$0.wasReplay && $0.needsRetry })
    }
}
