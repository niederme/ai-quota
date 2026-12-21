import AppKit
import XCTest
@testable import AIQuotaKit

@MainActor
final class LoginAttemptTests: XCTestCase {
    // MARK: - Results from before a retry

    func testAResultFromBeforeTryAgainIsDropped() {
        let signIn = LoginAttemptGate()
        let beforeRetry = signIn.token   // a page lookup or cookie check starts
        XCTAssertTrue(signIn.accepts(beforeRetry))

        signIn.startOver()               // the person presses Try again

        // The earlier work reports back late: it is no longer wanted.
        XCTAssertFalse(signIn.accepts(beforeRetry))
        // Work started for the new attempt, such as a fresh cookie check, is.
        let afterRetry = signIn.token
        XCTAssertTrue(signIn.accepts(afterRetry))
        XCTAssertFalse(signIn.isOver)
    }

    func testTheSignInEndsOnceAndTakesNothingAfterwards() {
        let signIn = LoginAttemptGate()
        let token = signIn.token
        XCTAssertTrue(signIn.finish())
        XCTAssertFalse(signIn.finish(), "a second outcome must not be reported")
        XCTAssertFalse(signIn.accepts(token))
        // Trying again after the sign-in is over changes nothing.
        signIn.startOver()
        XCTAssertEqual(signIn.token, token)
        XCTAssertFalse(signIn.accepts(signIn.token))
    }

    // MARK: - The retry sheet

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 320, height: 200),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        return window
    }

    private func press(_ response: NSApplication.ModalResponse, on window: NSWindow) throws {
        window.endSheet(try XCTUnwrap(window.attachedSheet), returnCode: response)
    }

    func testEachButtonReportsItsChoiceOnce() throws {
        let window = makeWindow()
        defer { window.close() }
        let prompt = LoginRetryPrompt()
        var choices: [LoginRetryPrompt.Choice] = []

        prompt.show(on: window) { choices.append($0) }
        XCTAssertTrue(prompt.isShowing)
        // Asking again while it is up does not stack a second sheet.
        prompt.show(on: window) { choices.append($0) }
        try press(.alertFirstButtonReturn, on: window)
        XCTAssertEqual(choices, [.tryAgain])
        XCTAssertFalse(prompt.isShowing)
        XCTAssertNil(window.attachedSheet)

        prompt.show(on: window) { choices.append($0) }
        try press(.alertSecondButtonReturn, on: window)
        XCTAssertEqual(choices, [.tryAgain, .cancel])
        XCTAssertNil(window.attachedSheet)
    }

    /// The sign-in finishes, or its window is closed, while the sheet is up.
    func testTheSheetComesDownWithoutAChoiceWhenTheSignInMovesOn() {
        let window = makeWindow()
        let prompt = LoginRetryPrompt()
        var choices: [LoginRetryPrompt.Choice] = []
        prompt.show(on: window) { choices.append($0) }
        XCTAssertNotNil(window.attachedSheet)

        prompt.dismiss()
        window.close()

        XCTAssertTrue(choices.isEmpty, "nobody pressed a button")
        XCTAssertFalse(prompt.isShowing)
        XCTAssertNil(window.attachedSheet)
        XCTAssertFalse(window.isVisible)
        // Dismissing again, with nothing showing, is harmless.
        prompt.dismiss()
    }

    /// How the window uses the two together: a choice made on the sheet after
    /// the sign-in has ended is ignored, and Cancel ends the sign-in.
    func testCancelEndsTheSignInAndALateChoiceIsIgnored() throws {
        let window = makeWindow()
        defer { window.close() }
        let prompt = LoginRetryPrompt()
        let signIn = LoginAttemptGate()
        var outcomes: [String] = []
        let handle: (LoginRetryPrompt.Choice) -> Void = { choice in
            guard !signIn.isOver else { return }
            switch choice {
            case .tryAgain: signIn.startOver(); outcomes.append("started over")
            case .cancel: if signIn.finish() { outcomes.append("cancelled") }
            }
        }

        prompt.show(on: window, onChoice: handle)
        try press(.alertSecondButtonReturn, on: window)
        XCTAssertEqual(outcomes, ["cancelled"])
        XCTAssertTrue(signIn.isOver)

        // The sheet somehow reports Try again after that: nothing restarts.
        prompt.show(on: window, onChoice: handle)
        try press(.alertFirstButtonReturn, on: window)
        XCTAssertEqual(outcomes, ["cancelled"])
    }
}
