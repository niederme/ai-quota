import AppKit

/// Tells the results of the sign-in attempt in progress from those of one
/// that was started over, and from anything arriving after the sign-in ended.
///
/// Work that reports back later (a cookie check, a look at the page) takes
/// the current `token` when it starts and hands it back with its result.
/// Starting over changes the token, so a result from before is dropped;
/// work started afterwards is accepted as usual.
@MainActor
final class LoginAttemptGate {
    private(set) var token = 0
    private(set) var isOver = false

    /// The person asked to start the sign-in again in the same window.
    func startOver() {
        guard !isOver else { return }
        token += 1
    }

    func accepts(_ token: Int) -> Bool { !isOver && token == self.token }

    /// Ends the sign-in. Returns false if it had already ended, so that only
    /// one outcome is ever reported.
    func finish() -> Bool {
        guard !isOver else { return false }
        isOver = true
        return true
    }
}

/// The sheet a sign-in window shows when the last step of the sign-in did
/// not load. It covers a callback that failed to load, not one the server
/// answered with an error page: that page loads normally and is the site's
/// own to show.
@MainActor
final class LoginRetryPrompt {
    enum Choice: Equatable { case tryAgain, cancel }

    private weak var window: NSWindow?
    private weak var sheet: NSWindow?

    var isShowing: Bool { sheet != nil }

    /// Shows the sheet unless one is already up. `onChoice` is called only
    /// when the person presses a button, never when the sheet is dismissed
    /// because the sign-in moved on without it.
    func show(on window: NSWindow, onChoice: @escaping (Choice) -> Void) {
        guard sheet == nil, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Couldn’t finish sign-in", bundle: .module)
        alert.addButton(withTitle: String(localized: "Try again", bundle: .module))
        alert.addButton(withTitle: String(localized: "Cancel", bundle: .module))
        self.window = window
        self.sheet = alert.window
        alert.beginSheetModal(for: window) { [weak self] response in
            self?.sheet = nil
            switch response {
            case .alertFirstButtonReturn: onChoice(.tryAgain)
            case .alertSecondButtonReturn: onChoice(.cancel)
            default: break
            }
        }
    }

    /// Takes the sheet down without a choice, for when the sign-in finishes
    /// or is closed while it is showing.
    func dismiss() {
        guard let sheet, let window else { return }
        self.sheet = nil
        window.endSheet(sheet)
    }
}
