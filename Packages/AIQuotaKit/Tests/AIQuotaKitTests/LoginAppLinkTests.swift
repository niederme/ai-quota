import Foundation
import Testing

@Suite("Login app links")
struct LoginAppLinkTests {
    @Test("login windows load sign-in callbacks without handing them to apps")
    func loginWindowsSkipAppLinks() throws {
        let claude = try String(
            contentsOf: packageRoot.appending(path: "Sources/AIQuotaKit/Auth/ClaudeAuthCoordinator.swift"),
            encoding: .utf8
        )
        let codex = try String(
            contentsOf: packageRoot.appending(path: "Sources/AIQuotaKit/Auth/CodexAuthCoordinator.swift"),
            encoding: .utf8
        )
        let policy = "WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2)!"

        #expect(navigationDelegate(of: "CoordLoginWindowController", in: claude).contains(policy))
        #expect(navigationDelegate(of: "CodexLoginWindowController", in: codex).contains(policy))
    }

    private func navigationDelegate(of type: String, in source: String) -> Substring {
        guard let start = source.range(of: "extension \(type): WKNavigationDelegate {"),
              let end = source.range(of: "\n}\n", range: start.upperBound..<source.endIndex)
        else { return "" }
        return source[start.upperBound..<end.lowerBound]
    }

    private var packageRoot: URL {
        URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }
}
