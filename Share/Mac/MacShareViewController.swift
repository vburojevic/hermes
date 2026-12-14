import AppKit
import SwiftUI

/// Entry point for the Mac Share extension, Hermes in the Share menu (`docs/composer.md` §8.6).
///
/// The same sheet, session, model and loader as on iPhone and iPad: `ShareSession` stages the
/// shared items in the App Group and hands them to Hermes (§8.4). This controller only hosts the
/// sheet and opens Hermes through `NSWorkspace`.
final class MacShareViewController: NSViewController {
    private var session: ShareSession?

    override var nibName: NSNib.Name? { nil }

    override func loadView() {
        let session = ShareSession(context: extensionContext, hint: ShareIntentHint()) { url in
            NSWorkspace.shared.open(url)
        }
        self.session = session

        let size = NSSize(width: 480, height: 600)
        let host = NSHostingView(rootView: ShareSheetView(model: session.model))
        host.frame = NSRect(origin: .zero, size: size)
        view = host
        preferredContentSize = size
        session.start()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        // Closing the sheet any other way than Open in Hermes keeps nothing (`docs/composer.md` §8.1).
        session?.sheetClosed()
    }
}
