import AppKit
import WebKit

/// The popup windows a sign-in window has open for third-party sign-in.
///
/// A popup can go away three ways: the page closes it, the person clicks its
/// close button, or the sign-in window tears everything down. Each path ends
/// in the same teardown, which runs once per popup: the popup stops loading,
/// stops reporting to the sign-in window, and is forgotten. A popup that has
/// been torn down is no longer part of the sign-in, so anything it still
/// reports is ignored.
@MainActor
final class LoginPopupWindows: NSObject, NSWindowDelegate {
    private var windows: [NSWindow] = []

    /// Called once for each popup as it is torn down.
    var onTearDown: ((WKWebView) -> Void)?

    var count: Int { windows.count }

    func contains(_ webView: WKWebView) -> Bool {
        windows.contains { $0.contentView === webView }
    }

    @discardableResult
    func host(_ popup: WKWebView, title: String, show: Bool = true) -> NSWindow {
        let win = NSWindow(contentRect: popup.frame,
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = title
        win.contentView = popup
        win.isReleasedWhenClosed = false
        win.level = .floating
        win.delegate = self
        windows.append(win)
        if show {
            win.center()
            win.makeKeyAndOrderFront(nil)
        }
        return win
    }

    /// The page asked for its popup to close.
    func close(hosting webView: WKWebView) {
        guard let win = windows.first(where: { $0.contentView === webView }) else { return }
        tearDown(win, closeWindow: true)
    }

    func closeAll() {
        for win in windows { tearDown(win, closeWindow: true) }
    }

    /// The person closed the popup, or one of the calls above did.
    func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? NSWindow else { return }
        tearDown(win, closeWindow: false)
    }

    private func tearDown(_ win: NSWindow, closeWindow: Bool) {
        // Forgetting the window first makes every later call for it a no-op,
        // including the close notification that closing it sends.
        guard let index = windows.firstIndex(where: { $0 === win }) else { return }
        windows.remove(at: index)
        win.delegate = nil
        if let popup = win.contentView as? WKWebView {
            popup.stopLoading()
            popup.navigationDelegate = nil
            popup.uiDelegate = nil
            onTearDown?(popup)
        }
        if closeWindow { win.close() }
    }
}
