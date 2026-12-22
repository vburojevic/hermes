import Foundation

/// Bytes that arrived whole but aren't a picture the app can show, so the state says that
/// rather than "couldn't load" (`docs/errors.md` §10.2 media.couldntLoad).
public struct MediaUndecodable: Error, Sendable, Equatable {
    public init() {}
}

// MARK: - Attachments (§10.1)

extension Problem {
    /// The title of the alert every attachment refusal shows in (`docs/errors.md` §10.1).
    public static var attachTitle: String { String(localized: "Can't Attach") }

    /// `file.pickFailed`: what was picked couldn't be opened, with the reason when the system
    /// gave one.
    public static func attachPickFailed(_ error: (any Error)?) -> Problem {
        Problem("file.pickFailed", .files, "§10.1", headline: attachTitle,
                cause: error.flatMap(fileReason) ?? String(localized: "What you picked couldn't be opened."),
                fix: [String(localized: "Try picking it again.")], detail: error.map(errorDetail))
    }

    /// `file.pictureLoad`: a picked photo didn't load or decode, so it isn't attached.
    public static func attachPicture(name: String?) -> Problem {
        Problem("file.pictureLoad", .files, "§10.1", tone: .warning, headline: attachTitle,
                cause: name.map { String(localized: "“\($0)” couldn't be read, so it isn't attached.") }
                    ?? String(localized: "A picture couldn't be read, so it isn't attached."),
                fix: [String(localized: "Try picking it again.")])
    }

    /// `file.noPictures`: this chat sends text only, so a picture needs Bot Mode.
    public static func attachNoPictures() -> Problem {
        Problem("file.noPictures", .files, "§10.1", tone: .refusal, headline: attachTitle,
                cause: String(localized: "This chat can't send pictures."),
                fix: [String(localized: "Turn on Bot Mode to send them.")], actions: [.setUpBotMode])
    }

    /// `file.notText`: a file that isn't text, in a chat that sends text files and PDFs only.
    public static func attachNotText(name: String) -> Problem {
        Problem("file.notText", .files, "§10.1", tone: .refusal, headline: attachTitle,
                cause: String(localized: "“\(name)” isn't text, and this chat can only send text files and PDFs."),
                fix: [String(localized: "Turn on Bot Mode to send any file.")], actions: [.setUpBotMode])
    }

    /// `file.tooLarge`: over the app's own limit, said as `FileUpload.appLimit`.
    public static func attachTooLarge(name: String) -> Problem {
        let limit = Int64(FileUpload.appLimit).formatted(.byteCount(style: .memory))
        return Problem("file.tooLarge", .files, "§10.1", tone: .refusal, headline: attachTitle,
                       cause: String(localized: "“\(name)” is too large to send. Files can be up to \(limit)."))
    }

    /// `file.unreadable`: the file couldn't be read, with the reason when it's known.
    public static func attachUnreadable(name: String, error: (any Error)? = nil) -> Problem {
        let reason = error.flatMap(fileReason)
        return Problem("file.unreadable", .files, "§10.1", headline: attachTitle,
                       cause: [String(localized: "“\(name)” couldn't be read."), reason].compactMap(\.self).joined(separator: " "),
                       detail: error.map(errorDetail))
    }

    /// `file.notDownloaded`: a file in iCloud or another provider didn't download.
    public static func attachNotDownloaded(name: String) -> Problem {
        Problem("file.notDownloaded", .files, "§10.1", tone: .warning, headline: attachTitle,
                cause: String(localized: "“\(name)” couldn't be downloaded."),
                fix: [String(localized: "Check your connection and attach it again.")])
    }

    /// `file.pdfAttach`: the pages of a PDF couldn't be read, so it went as a file instead.
    public static func attachPDFText(name: String) -> Problem {
        Problem("file.pdfAttach", .files, "§10.1", tone: .warning, headline: attachTitle,
                cause: String(localized: "Couldn't read the pages in “\(name)”."),
                fix: [String(localized: "It was sent as a file instead.")])
    }

    /// The "Can't Attach" alert's message for one or more refusals, one line each, the same
    /// refusal once.
    public static func attachMessage(_ problems: [Problem]) -> String {
        var lines: [String] = []
        for problem in problems {
            let line = [problem.cause, problem.fix.first].compactMap(\.self).joined(separator: " ")
            if !lines.contains(line) { lines.append(line) }
        }
        return lines.joined(separator: "\n")
    }

    /// Why the system couldn't open a picked file, in words that carry no path: it's in iCloud
    /// and didn't download, the app isn't allowed to read it, or it isn't there anymore.
    static func fileReason(_ error: any Error) -> String? {
        let error = error as NSError
        guard error.domain == NSCocoaErrorDomain || error.domain == NSPOSIXErrorDomain else { return nil }
        switch (error.domain, error.code) {
        case (NSCocoaErrorDomain, NSUbiquitousFileUnavailableError):
            return String(localized: "It's in iCloud and didn't download.")
        case (NSCocoaErrorDomain, NSFileReadNoPermissionError), (NSPOSIXErrorDomain, Int(EACCES)), (NSPOSIXErrorDomain, Int(EPERM)):
            return String(localized: "Hermes isn't allowed to read it.")
        case (NSCocoaErrorDomain, NSFileReadNoSuchFileError), (NSCocoaErrorDomain, NSFileNoSuchFileError), (NSPOSIXErrorDomain, Int(ENOENT)):
            return String(localized: "It isn't there anymore.")
        default:
            return nil
        }
    }
}

// MARK: - Pictures and video (§10.2)

extension Problem {
    /// Why a picture or video in the viewer or the File tab didn't open (`docs/errors.md` §10.2),
    /// from the state `MediaProblem.of` chose and the error behind it. `host` is the https
    /// server a web item comes from; nil for a file on the gateway. Bot Mode not being linked
    /// is a setup state the media view draws itself, so it has no card here.
    public static func media(
        _ kind: MediaProblem, error: (any Error)?, fileName: String, video: Bool, host: String? = nil,
        in context: Context
    ) -> Problem {
        var context = context
        context.place = .backend
        let gateway = context.nameWord
        switch kind {
        case .gone:
            return Problem(
                "media.gone", .files, "§10.2", tone: .warning,
                headline: video ? String(localized: "This video is gone") : String(localized: "This picture is gone"),
                cause: host == nil
                    ? String(localized: "\(fileName) isn't on \(gateway) anymore.")
                    : String(localized: "\(fileName) isn't on \(host ?? "") anymore."),
                fix: [String(localized: "Ask Hermes to send it again.")])
        case .tooBig(let bytes):
            let size = bytes.formatted(.byteCount(style: .file))
            let limit = MediaViewing.maxBytes.formatted(.byteCount(style: .file))
            return Problem(
                "media.tooBig", .files, "§10.2", tone: .warning,
                headline: video ? String(localized: "This video is too big to open") : String(localized: "This picture is too big to open"),
                cause: video
                    ? String(localized: "It's \(size), and the app opens videos up to \(limit).")
                    : String(localized: "It's \(size), and the app opens pictures up to \(limit)."),
                fix: [String(localized: "Ask Hermes for a smaller copy.")])
        case .notAllowed:
            return Problem(
                "media.notAllowed", .files, "§10.2", tone: .refusal,
                headline: String(localized: "Hermes doesn't share this file"),
                cause: host == nil
                    ? String(localized: "\(gateway) keeps files like this one private, so the app can't open it.")
                    : String(localized: "\(host ?? "") didn't let the app read it."),
                actions: [.copyDetails], detail: http(403))
        case .couldntLoad, .couldntPlay, .needsBotMode:
            let headline = video ? String(localized: "Couldn't play this video") : String(localized: "Couldn't load this picture")
            if error is MediaUndecodable || error.map({ $0 as? RemotePicture.Failure == .notAPicture }) == true {
                return Problem(
                    "media.couldntLoad", .files, "§10.2", headline: headline,
                    cause: String(localized: "This file isn't a picture this app can show."),
                    fix: [String(localized: "Ask Hermes to send it as a PNG or JPEG.")])
            }
            let id = video ? "media.couldntPlay" : "media.couldntLoad"
            if let host {
                let status = error.flatMap { statusCode(of: $0) }
                return Problem(
                    id, .files, "§10.2", headline: headline,
                    cause: status.map { String(localized: "\(host) answered \(String($0)).") }
                        ?? (video ? String(localized: "Couldn't stream it from \(host).") : String(localized: "Can't reach \(host).")),
                    fix: [String(localized: "Try again later.")], actions: [.tryAgain],
                    detail: status.map(http) ?? error.map(Self.errorDetail))
            }
            guard let error else {
                return Problem(id, .files, "§10.2", headline: headline,
                               cause: String(localized: "\(gateway) stopped sending it."), actions: [.tryAgain])
            }
            let base = Problem.of(error, in: context)
            var cause = reason(base)
            if let status = serverStatus(error, base: base) {
                cause = String(localized: "\(gateway) failed to send it (\(String(status))).")
            }
            return Problem(id, .files, "§10.2", tone: base.tone == .refusal ? .refusal : .error, headline: headline,
                           cause: cause, fix: base.fix, actions: [.tryAgain, .copyDetails], detail: base.detail ?? errorDetail(error))
        }
    }

    /// `media.inlineUnavailable` and `media.referenceFailed`: a picture in a reply or a widget
    /// that didn't load. It reads like the viewer's state for the same error, and its
    /// placeholder shows `pictureNote`. `host` is the web server a remote picture is on; nil for
    /// a file on the gateway.
    public static func inlinePicture(_ error: any Error, host: String? = nil, inWidget: Bool = false, in context: Context) -> Problem {
        let base = media(MediaProblem.of(error, video: false), error: error, fileName: String(localized: "This picture"),
                         video: false, host: host, in: context)
        return Problem(inWidget ? "media.referenceFailed" : "media.inlineUnavailable", .files, "§10.2", tone: base.tone,
                       headline: base.headline, cause: base.cause, fix: base.fix, detail: base.detail)
    }

    /// `media.inlineBlocked`: an image a reply names that isn't on a web address (a local file,
    /// another app's scheme, or http on the internet), so it's never fetched.
    public static func inlineBlocked() -> Problem {
        Problem("media.inlineBlocked", .files, "§10.2", tone: .refusal, headline: String(localized: "Image not loaded"),
                cause: String(localized: "This image isn't on a web address, so it isn't loaded."))
    }

    /// The one line a picture's placeholder has room for: why it failed when that's known (the
    /// cause of a load that failed), otherwise the state itself ("This picture is gone").
    public var pictureNote: String {
        if id == "media.inlineBlocked" { return cause ?? headline }
        if let cause, headline == String(localized: "Couldn't load this picture") { return cause }
        return headline
    }

    /// `link.blocked`: a link in a chat with a scheme other than the web or mail. The app never
    /// opens it, and says so at the tap.
    public static func linkBlocked(_ url: URL) -> Problem {
        let scheme = url.scheme?.lowercased() ?? ""
        return Problem("link.blocked", .files, "§10.2", tone: .refusal, headline: String(localized: "This link didn't open"),
                       cause: scheme.isEmpty
                           ? String(localized: "Hermes doesn't open links like this from chats.")
                           : String(localized: "Hermes doesn't open \(scheme) links from chats."),
                       fix: [String(localized: "Links from chats can carry instructions from pages Hermes read, so only web and mail links open.")])
    }

    /// `media.photoFailed`: Photos turned the picture away for a reason other than access.
    public static func photoSave(_ error: any Error) -> Problem {
        Problem(
            "media.photoFailed", .files, "§10.2", headline: String(localized: "Couldn't save to Photos"),
            cause: systemReason(error) ?? String(localized: "Photos didn't take the picture."),
            detail: errorDetail(error), fallback: String(localized: "You can share it instead."))
    }

    /// `media.exportFailed`: the Mac couldn't write the picture where the person chose.
    public static func export(_ error: any Error, fileName: String) -> Problem {
        Problem(
            "media.exportFailed", .files, "§10.2", headline: String(localized: "Couldn't save \(fileName)"),
            cause: systemReason(error) ?? String(localized: "The Mac couldn't write the file there."),
            fix: [String(localized: "Choose another folder and save again.")], detail: errorDetail(error))
    }
}

// MARK: - The Inspector (§10.3)

extension Problem {
    /// `insp.fileOpen`: a File tab's text that didn't load. A file Hermes keeps private is a
    /// refusal with nothing to try again; a missing route is the update row.
    public static func fileOpen(_ error: any Error, in context: Context) -> Problem {
        var context = context
        context.place = .backend
        let headline = String(localized: "Couldn't open this file")
        // A document or a file to save is read whole in memory, so its size is held to the same
        // limit as a picture's (`MediaViewing.maxBytes`).
        if error is MediaTooBig {
            return Problem("insp.fileOpen", .files, "§10.3", tone: .warning, headline: headline,
                           cause: String(localized: "This file is too big to open here."))
        }
        switch statusCode(of: error) {
        case 403?:
            return Problem(
                "insp.fileOpen", .files, "§10.3", tone: .refusal, headline: headline,
                cause: String(localized: "Hermes keeps this file private."),
                fix: [String(localized: "Hermes doesn't share files that can hold keys and passwords, such as .env, with the app. Open it on \(context.nameWord) instead.")],
                actions: [.copyDetails], detail: http(403))
        case 404? where !isMissingRoute(error):
            return Problem(
                "insp.fileOpen", .files, "§10.3", tone: .warning, headline: headline,
                cause: String(localized: "It isn't on \(context.nameWord) anymore."),
                fix: [String(localized: "Hermes may have moved or deleted it. Ask Hermes where it went.")],
                actions: [.tryAgain], detail: http(404))
        case 413?:
            return Problem("insp.fileOpen", .files, "§10.3", tone: .warning, headline: headline,
                           cause: String(localized: "This file is too big to open here."), detail: http(413))
        case 415?:
            return Problem("insp.fileOpen", .files, "§10.3", tone: .warning, headline: headline,
                           cause: String(localized: "This file isn't text."), detail: http(415))
        default:
            let base = Problem.of(error, in: context)
            if base.id.hasSuffix("versionGap") { return base }
            if let status = serverStatus(error, base: base) {
                return Problem(
                    "insp.fileOpen", .files, "§10.3", headline: headline,
                    cause: String(localized: "\(context.nameWord) couldn't read it (\(String(status)))."),
                    fix: [String(localized: "Try again. If it keeps failing, restart `hermes serve` on \(context.nameWord).")],
                    actions: [.tryAgain, .copyDetails], detail: http(status))
            }
            return Problem("insp.fileOpen", .files, "§10.3", headline: headline, cause: reason(base), fix: base.fix,
                           actions: [.tryAgain, .copyDetails], detail: base.detail ?? errorDetail(error))
        }
    }

    /// `insp.fileSave`: Save didn't write the file. The edit stays, so Save tries again.
    public static func fileSave(_ error: any Error, in context: Context) -> Problem {
        var context = context
        context.place = .backend
        let cause: String
        switch statusCode(of: error) {
        case 403?: cause = String(localized: "Hermes keeps this file private, so the app can't change it.")
        case 413?: cause = String(localized: "The file is too big to save from here.")
        default: cause = reason(Problem.of(error, in: context))
        }
        return Problem("insp.fileSave", .files, "§10.3", headline: String(localized: "Couldn't save"), cause: cause,
                       fix: [String(localized: "Your edit is still here. Save again once it's fixed.")],
                       actions: [.copyDetails], detail: statusCode(of: error).map(http) ?? errorDetail(error))
    }

    /// `insp.filesRoot` and `insp.filesSubfolder`: a folder in the Files tab that didn't list.
    public static func folderList(_ error: any Error, folder: String, in context: Context) -> Problem {
        var context = context
        context.place = .backend
        let base = Problem.of(error, in: context)
        return Problem("insp.filesRoot", .files, "§10.3", headline: String(localized: "Couldn't list \(folder)"),
                       cause: reason(base), fix: base.fix, actions: [.tryAgain, .copyDetails], detail: base.detail ?? errorDetail(error))
    }

    /// A folder Hermes answered for with its own reason ("Not a folder Hermes can read.").
    public static func folderList(message: String, folder: String) -> Problem {
        Problem("insp.filesRoot", .files, "§10.3", headline: String(localized: "Couldn't list \(folder)"),
                cause: firstLine(message), actions: [.tryAgain])
    }

    /// `insp.changesLoad`: the Changes tab's list didn't load. Never shown as "no changes".
    public static func changesLoad(_ error: any Error, in context: Context) -> Problem {
        var context = context
        context.place = .backend
        let base = Problem.of(error, in: context)
        if base.id.hasSuffix("versionGap") { return base }
        return Problem("insp.changesLoad", .files, "§10.3", headline: String(localized: "Couldn't load the changes"),
                       cause: reason(base), fix: base.fix, actions: [.tryAgain, .copyDetails], detail: base.detail ?? errorDetail(error))
    }

    /// `insp.changesDiff`: the selected file's diff didn't load.
    public static func changesDiff(_ error: any Error, in context: Context) -> Problem {
        var context = context
        context.place = .backend
        let base = Problem.of(error, in: context)
        return Problem("insp.changesDiff", .files, "§10.3", headline: String(localized: "Couldn't load this diff"),
                       cause: reason(base), actions: [.tryAgain, .copyDetails], detail: base.detail ?? errorDetail(error))
    }

    /// `insp.changesShip`: staging, drafting, committing or the pull request failed, in
    /// Hermes's words (git's or gh's) when it gave them. `verb` is what was asked: "commit and
    /// push".
    public static func changesShip(_ error: any Error, verb: String, in context: Context) -> Problem {
        var context = context
        context.place = .backend
        let base = Problem.of(error, in: context)
        return Problem("insp.changesShip", .files, "§10.3", headline: String(localized: "Couldn't \(verb)"),
                       cause: reason(base), fix: base.fix, actions: [.copyDetails], detail: base.detail ?? errorDetail(error))
    }
}

// MARK: - Preview and the Bot Screen (§10.3)

extension Problem {
    /// `insp.previewBadAddress`: the address isn't one the Preview can load.
    public static func previewBadAddress() -> Problem {
        Problem("insp.previewBadAddress", .files, "§10.3", tone: .warning, headline: String(localized: "This page didn't load"),
                cause: String(localized: "This address can't be opened."))
    }

    /// `insp.previewFailed`: a page that didn't load says why in the §5 row's words for the
    /// page's own host, not the gateway's. A refused localhost connection is `reachNote`, never
    /// this card.
    public static func previewLoad(_ error: any Error, host: String?, in context: Context) -> Problem {
        var context = context
        context.place = .gateway
        context.host = host ?? context.host
        context.port = nil
        context.name = nil
        let base = Problem.of(error, in: context)
        return Problem("insp.previewFailed", .files, "§10.3", tone: base.tone == .refusal ? .refusal : .error,
                       headline: String(localized: "This page didn't load"), cause: reason(base),
                       actions: [.tryAgain, .copyDetails], detail: base.detail ?? errorDetail(error))
    }

    /// `insp.previewRestart`: Hermes's helper couldn't restart the dev server, so the app sent
    /// the same request as a message instead.
    public static func previewRestart(_ error: any Error, in context: Context) -> Problem {
        var context = context
        context.place = .backend
        return Problem("insp.previewRestart", .files, "§10.3", tone: .warning,
                       headline: String(localized: "Couldn't restart the preview, so Hermes was asked to"),
                       cause: reason(Problem.of(error, in: context)),
                       fix: [String(localized: "Hermes answers in the chat. Try Again once it says the page is shared.")],
                       actions: [.tryAgain, .copyDetails], detail: errorDetail(error))
    }

    /// `insp.screenStart`: Start Screen was refused, in Hermes's words (missing packages, too
    /// little memory).
    public static func screenStart(_ error: any Error, in context: Context) -> Problem {
        var context = context
        context.place = .backend
        let base = Problem.of(error, in: context)
        return Problem("insp.screenStart", .files, "§10.3", headline: String(localized: "The screen didn't start"),
                       cause: reason(base), fix: base.fix, actions: [.copyDetails], detail: base.detail ?? errorDetail(error))
    }

    /// `insp.screenLease`: taking control or handing it back failed.
    public static func screenLease(_ error: any Error, taking: Bool, in context: Context) -> Problem {
        var context = context
        context.place = .backend
        let base = Problem.of(error, in: context)
        return Problem("insp.screenLease", .files, "§10.3", tone: .warning,
                       headline: taking ? String(localized: "Couldn't take control") : String(localized: "Couldn't hand it back"),
                       cause: reason(base), actions: [.copyDetails], detail: base.detail ?? errorDetail(error))
    }

    /// `insp.screenClosed`: the screen didn't open, with the reason Hermes gave or the §5
    /// short cause.
    public static func screenClosed(_ error: any Error, in context: Context) -> Problem {
        var context = context
        context.place = .backend
        let base = Problem.of(error, in: context)
        return Problem("insp.screenClosed", .files, "§10.3", headline: String(localized: "Couldn't show the screen"),
                       cause: reason(base), actions: [.tryAgain, .copyDetails], detail: base.detail ?? errorDetail(error))
    }

    /// `insp.screenClosed`, from a reason with no error behind it: Hermes answered without a
    /// ticket, the screen's own protocol failed, or Bot Mode isn't connected (`insp.screenSilent`).
    public static func screenClosed(reason: String) -> Problem {
        Problem("insp.screenClosed", .files, "§10.3", headline: String(localized: "Couldn't show the screen"),
                cause: firstLine(reason), actions: [.tryAgain])
    }

    /// `insp.screenSilent`: Bot Mode isn't connected, so there's no screen to open.
    public static func screenWithoutBotMode(in context: Context) -> Problem {
        screenClosed(reason: String(localized: "Bot Mode isn't connected to \(context.nameWord)."))
    }

    /// `insp.screenClosed`: Hermes answered the request to watch the screen without a ticket.
    public static func screenNotOpened(in context: Context) -> Problem {
        screenClosed(reason: String(localized: "\(context.nameWord) didn't open the screen."))
    }

    /// `insp.screenCloseCode`: the screen's socket closed with Hermes's code. 4403 is a refusal
    /// that reconnecting can't fix.
    public static func screenCloseCode(_ code: Int, in context: Context) -> Problem {
        let detail = Detail(domain: "WebSocket", code: code)
        switch code {
        case 4000:
            return Problem("insp.screenCloseCode", .files, "§10.3", tone: .warning,
                           headline: String(localized: "Someone else took control of the screen"),
                           cause: String(localized: "Another device took it, so this one stopped showing it."),
                           actions: [.tryAgain], detail: detail)
        case 4001:
            return Problem("insp.screenCloseCode", .files, "§10.3", tone: .warning,
                           headline: String(localized: "Hermes's screen stopped"), actions: [.tryAgain], detail: detail)
        case 4403:
            return Problem("insp.screenCloseCode", .files, "§10.3", tone: .refusal,
                           headline: String(localized: "\(context.nameWord) doesn't allow viewing its screen from here"),
                           cause: String(localized: "Hermes's backend lets only its own host and allowed origins watch the screen."),
                           fix: [String(localized: "On \(context.nameWord), run `hermes serve --host 0.0.0.0`, or add this \(context.deviceWord)'s address to the backend's allowed origins.")],
                           actions: [.copyDetails], detail: detail)
        default:
            return Problem("insp.screenCloseCode", .files, "§10.3", tone: .warning,
                           headline: String(localized: "The screen disconnected"), actions: [.tryAgain], detail: detail)
        }
    }
}

// MARK: - Helpers

extension Problem {
    /// The one sentence a file row borrows from the row an error has of its own: its cause, or
    /// its headline when that row has none ("This iPhone is offline", or Hermes's own message
    /// in `bot.httpMessage`). The card already says where it happened, so the backend rows'
    /// "Bot Mode: " goes.
    static func reason(_ base: Problem) -> String {
        if let cause = base.cause { return cause }
        let prefix = String(localized: "Bot Mode: \("")")
        let message = base.message
        return message.hasPrefix(prefix) ? String(message.dropFirst(prefix.count)) : message
    }

    /// A server error (5xx) Hermes gave no words for, which the shared rows word as a proxy's
    /// and the file rows word as the read that failed.
    static func serverStatus(_ error: any Error, base: Problem) -> Int? {
        guard let status = statusCode(of: error), (500...599).contains(status), base.id != "bot.httpMessage" else { return nil }
        return status
    }

    /// The HTTP status behind a file read, from the backend or the gateway.
    static func statusCode(of error: any Error) -> Int? {
        switch error {
        case BackendClient.Failure.http(let status, _): status
        case HermesError.server(let status, _, _): status
        case HermesError.requestTooLarge: 413
        case HermesError.notFound: 404
        case RemotePicture.Failure.status(let status): status
        default: nil
        }
    }

    /// A 404 that means this Hermes has no such route, not that the file is gone.
    static func isMissingRoute(_ error: any Error) -> Bool {
        switch error {
        case BackendClient.Failure.http(404, let message?): HermesVersionGap.isMissingRoute(message)
        case HermesError.notFound(let message?): HermesVersionGap.isMissingRoute(message)
        default: false
        }
    }

    /// The system's own reason for a local failure (Photos, the file system), which it already
    /// words for people; nil when it has none.
    static func systemReason(_ error: any Error) -> String? {
        let error = error as NSError
        let text = error.localizedFailureReason ?? error.localizedDescription
        return text.isEmpty ? nil : text
    }

    static func errorDetail(_ error: any Error) -> Detail {
        let token = (error as? GatewayRPCError).flatMap { MachineToken.token(in: $0.message) }
        let error = error as NSError
        return Detail(domain: error.domain, code: error.code, token: token)
    }
}
