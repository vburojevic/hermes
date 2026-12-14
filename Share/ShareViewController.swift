import HermesPush
import Intents
import SwiftUI
import UIKit

/// Entry point for the iOS Share Extension (`docs/composer.md` §8).
///
/// Hosts `ShareSheetView` for a `ShareSession`, which stages the shared items and hands them to
/// Hermes (§8.4). This controller adds what only iOS has: the Share Sheet suggestion the person
/// picked and opening Hermes through the responder chain.
final class ShareViewController: UIViewController {
    private var session: ShareSession?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(Palette.sheetBackground)
        // iPad shows the sheet as a 600 × 720 pt form sheet (`docs/composer.md` §8.1).
        preferredContentSize = CGSize(width: 600, height: 720)

        let session = ShareSession(context: extensionContext, hint: intentHint()) { [weak self] url in
            self?.openHostApp(url)
        }
        self.session = session

        let host = UIHostingController(rootView: ShareSheetView(model: session.model))
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
        session.start()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // A swipe down closes the sheet like ✕ (`docs/composer.md` §8.1).
        session?.sheetClosed()
    }

    private func intentHint() -> ShareIntentHint {
        guard let intent = extensionContext?.intent as? INSendMessageIntent else { return ShareIntentHint() }
        // A group intent names its conversation; its recipients are members (§8.7). A team's id
        // marks one too, for a team notice whose room came without a name.
        let namesTeam = intent.conversationIdentifier.flatMap(ShareSuggestionID.parse)?.handle.hasPrefix("room/") == true
        if intent.speakableGroupName != nil || namesTeam {
            return ShareIntentHint(conversationIdentifier: intent.conversationIdentifier)
        }
        let recipient = intent.recipients?.first { !$0.isMe } ?? intent.sender
        return ShareIntentHint(
            handle: recipient?.personHandle?.value,
            customIdentifier: recipient?.customIdentifier,
            conversationIdentifier: intent.conversationIdentifier
        )
    }

    /// Asks iOS to open the containing Hermes app via the responder chain. If iOS doesn't switch
    /// apps, the staged share waits in the App Group and Hermes picks it up on its next launch
    /// (`docs/composer.md` §8.4).
    private func openHostApp(_ url: URL) {
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(url, options: [:], completionHandler: nil)
                return
            }
            responder = current.next
        }
    }
}
