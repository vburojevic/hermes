import Foundation
import Testing
@testable import HermesKit

/// Files, pictures, video and the Inspector say why a file can't be read (`docs/errors.md` §10.1,
/// §10.2, §10.3). The strings are the catalog's, so a drift on either side fails a test.
@Suite("Problems with files")
struct ProblemFilesTests {
    private static let context = Problem.Context(place: .backend, host: "mac-studio.local", port: 9119, name: "Studio", device: .iphone)

    // MARK: The File tab (§10.3)

    @Test func aPrivateFileIsARefusalWithNothingToTryAgain() {
        let problem = Problem.fileOpen(BackendClient.Failure.http(403, "Access to sensitive files is not allowed"), in: Self.context)
        #expect(problem.id == "insp.fileOpen")
        #expect(problem.section == "§10.3")
        #expect(problem.tone == .refusal)
        #expect(problem.headline == "Couldn't open this file")
        #expect(problem.cause == "Hermes keeps this file private.")
        #expect(!problem.actions.contains(.tryAgain))
        #expect(problem.detail == Problem.Detail(domain: "HTTP", code: 403, status: 403))
    }

    @Test func aMissingFileSaysItMovedAndAMissingRouteSaysUpdate() {
        let gone = Problem.fileOpen(BackendClient.Failure.http(404, "File not found"), in: Self.context)
        #expect(gone.cause == "It isn't on Studio anymore.")
        #expect(gone.actions == [.tryAgain])

        let route = Problem.fileOpen(BackendClient.Failure.http(404, "No such API endpoint"), in: Self.context)
        #expect(route.id == "bot.versionGap")
    }

    @Test func tooBigAndNotTextAreTheirOwnCauses() {
        #expect(Problem.fileOpen(BackendClient.Failure.http(413, nil), in: Self.context).cause == "This file is too big to open here.")
        #expect(Problem.fileOpen(HermesError.requestTooLarge, in: Self.context).cause == "This file is too big to open here.")
        // A document or a file to save, read whole in memory, over the app's limit.
        #expect(Problem.fileOpen(MediaTooBig(bytes: 80_000_000), in: Self.context).cause == "This file is too big to open here.")
        #expect(Problem.fileOpen(BackendClient.Failure.http(415, nil), in: Self.context).cause == "This file isn't text.")
    }

    @Test func anyOtherFailureBorrowsItsRowsCauseAndTriesAgain() {
        let offline = Problem.fileOpen(URLError(.notConnectedToInternet), in: Self.context)
        #expect(offline.headline == "Couldn't open this file")
        #expect(offline.cause == "This iPhone is offline.")
        #expect(offline.actions == [.tryAgain, .copyDetails])
        #expect(offline.detail?.domain == NSURLErrorDomain)

        let message = Problem.fileOpen(BackendClient.Failure.http(500, "Disk is full"), in: Self.context)
        #expect(message.cause == "Disk is full.")

        let server = Problem.fileOpen(BackendClient.Failure.http(502, nil), in: Self.context)
        #expect(server.cause == "Studio couldn't read it (502).")
        #expect(server.fix == ["Try again. If it keeps failing, restart `hermes serve` on Studio."])
    }

    @Test func saveKeepsTheEditAndSaysWhy() {
        let problem = Problem.fileSave(BackendClient.Failure.http(403, "Access to sensitive files is not allowed"), in: Self.context)
        #expect(problem.id == "insp.fileSave")
        #expect(problem.headline == "Couldn't save")
        #expect(problem.cause == "Hermes keeps this file private, so the app can't change it.")
        #expect(problem.fix == ["Your edit is still here. Save again once it's fixed."])
    }

    @Test func aFolderNamesItselfAndItsCause() {
        let refused = Problem.folderList(message: "Not a folder Hermes can read.", folder: "hermes-site")
        #expect(refused.headline == "Couldn't list hermes-site")
        #expect(refused.cause == "Not a folder Hermes can read.")
        #expect(refused.actions == [.tryAgain])

        let offline = Problem.folderList(URLError(.notConnectedToInternet), folder: "hermes-site", in: Self.context)
        #expect(offline.cause == "This iPhone is offline.")
    }

    @Test func changesSayWhatFailedInHermessWords() {
        let load = Problem.changesLoad(BackendClient.Failure.http(500, "not a git repository"), in: Self.context)
        #expect(load.id == "insp.changesLoad")
        #expect(load.headline == "Couldn't load the changes")
        #expect(load.cause == "not a git repository.")
        #expect(load.actions.contains(.tryAgain))

        let diff = Problem.changesDiff(URLError(.timedOut), in: Self.context)
        #expect(diff.headline == "Couldn't load this diff")
        #expect(diff.actions.first == .tryAgain)

        let ship = Problem.changesShip(BackendClient.Failure.http(400, "rejected: non-fast-forward"), verb: "commit and push", in: Self.context)
        #expect(ship.headline == "Couldn't commit and push")
        #expect(ship.cause == "rejected: non-fast-forward.")
    }

    // MARK: Pictures and video (§10.2)

    @Test func mediaStatesSayWhichKindOfFile() {
        let tooBigVideo = Problem.media(.tooBig(bytes: 80_000_000), error: nil, fileName: "demo.mp4", video: true, in: Self.context)
        #expect(tooBigVideo.headline == "This video is too big to open")
        let tooBigPicture = Problem.media(.tooBig(bytes: 80_000_000), error: nil, fileName: "shot.png", video: false, in: Self.context)
        #expect(tooBigPicture.headline == "This picture is too big to open")

        let gone = Problem.media(.gone, error: nil, fileName: "shot.png", video: false, in: Self.context)
        #expect(gone.cause == "shot.png isn't on Studio anymore.")
        #expect(gone.fix == ["Ask Hermes to send it again."])

        let privateFile = Problem.media(.notAllowed, error: nil, fileName: "shot.png", video: false, in: Self.context)
        #expect(privateFile.tone == .refusal)
        #expect(!privateFile.actions.contains(.tryAgain))
    }

    @Test func aPictureThatDoesntDecodeSaysSoWithoutTryAgain() {
        let problem = Problem.media(.couldntLoad, error: MediaUndecodable(), fileName: "shot.png", video: false, in: Self.context)
        #expect(problem.id == "media.couldntLoad")
        #expect(problem.cause == "This file isn't a picture this app can show.")
        #expect(!problem.actions.contains(.tryAgain))
    }

    @Test func aFailedLoadGivesItsRealCause() {
        let server = Problem.media(.couldntLoad, error: BackendClient.Failure.http(502, nil), fileName: "shot.png", video: false, in: Self.context)
        #expect(server.cause == "Studio failed to send it (502).")
        #expect(server.actions.first == .tryAgain)

        let offline = Problem.media(.couldntPlay, error: URLError(.notConnectedToInternet), fileName: "demo.mp4", video: true, in: Self.context)
        #expect(offline.id == "media.couldntPlay")
        #expect(offline.headline == "Couldn't play this video")
        #expect(offline.cause == "This iPhone is offline.")

        let web = Problem.media(.couldntLoad, error: RemotePicture.Failure.status(500), fileName: "a.png", video: false,
                                host: "example.com", in: Self.context)
        #expect(web.cause == "example.com answered 500.")
    }

    @Test func localSaveFailuresCarryTheSystemsReason() {
        let error = NSError(domain: "PHPhotosErrorDomain", code: 3302, userInfo: [NSLocalizedFailureReasonErrorKey: "The picture's format isn't supported."])
        let photos = Problem.photoSave(error)
        #expect(photos.headline == "Couldn't save to Photos")
        #expect(photos.cause == "The picture's format isn't supported.")
        #expect(photos.fallback == "You can share it instead.")
        #expect(photos.detail == Problem.Detail(domain: "PHPhotosErrorDomain", code: 3302))

        let export = Problem.export(error, fileName: "shot.png")
        #expect(export.headline == "Couldn't save shot.png")
    }

    // MARK: Inline pictures and links (§10.2)

    @Test func anInlinePictureNotesItsCauseOrItsState() {
        let web = Problem.inlinePicture(RemotePicture.Failure.status(500), host: "example.com", in: Self.context)
        #expect(web.id == "media.inlineUnavailable")
        #expect(web.pictureNote == "example.com answered 500.")

        let webGone = Problem.inlinePicture(RemotePicture.Failure.status(404), host: "example.com", in: Self.context)
        #expect(webGone.pictureNote == "This picture is gone")
        #expect(webGone.cause == "This picture isn't on example.com anymore.")

        let offline = Problem.inlinePicture(URLError(.notConnectedToInternet), in: Self.context)
        #expect(offline.pictureNote == "This iPhone is offline.")

        let undecodable = Problem.inlinePicture(MediaUndecodable(), in: Self.context)
        #expect(undecodable.pictureNote == "This file isn't a picture this app can show.")

        let gone = Problem.inlinePicture(BackendClient.Failure.http(404, "File not found"), inWidget: true, in: Self.context)
        #expect(gone.id == "media.referenceFailed")
        #expect(gone.pictureNote == "This picture is gone")

        let blocked = Problem.inlineBlocked()
        #expect(blocked.tone == .refusal)
        #expect(blocked.pictureNote == "This image isn't on a web address, so it isn't loaded.")
    }

    @Test func aBlockedLinkNamesItsSchemeAndWhy() {
        let problem = Problem.linkBlocked(URL(string: "hermesapp://settings")!)
        #expect(problem.id == "link.blocked")
        #expect(problem.tone == .refusal)
        #expect(problem.headline == "This link didn't open")
        #expect(problem.cause == "Hermes doesn't open hermesapp links from chats.")
        #expect(problem.actions.isEmpty)
    }

    // MARK: Attachments (§10.1)

    @Test func everyAttachRefusalIsTitledCantAttachAndNamesTheFile() {
        let problems = [
            Problem.attachPicture(name: "IMG_1.HEIC"), Problem.attachNoPictures(), Problem.attachNotText(name: "app.zip"),
            Problem.attachTooLarge(name: "movie.mov"), Problem.attachUnreadable(name: "notes.txt"),
            Problem.attachNotDownloaded(name: "deck.key"), Problem.attachPDFText(name: "scan.pdf"), Problem.attachPickFailed(nil),
        ]
        #expect(problems.allSatisfy { $0.headline == "Can't Attach" && $0.section == "§10.1" })
        #expect(Problem.attachPicture(name: "IMG_1.HEIC").cause == "“IMG_1.HEIC” couldn't be read, so it isn't attached.")
        #expect(Problem.attachNoPictures().fix == ["Turn on Bot Mode to send them."])
        #expect(Problem.attachNotText(name: "app.zip").cause == "“app.zip” isn't text, and this chat can only send text files and PDFs.")
        #expect(Problem.attachTooLarge(name: "movie.mov").cause?.hasPrefix("“movie.mov” is too large to send. Files can be up to 20") == true)
        #expect(Problem.attachNotDownloaded(name: "deck.key").fix == ["Check your connection and attach it again."])
        #expect(Problem.attachMessage([Problem.attachPDFText(name: "scan.pdf")]) == "Couldn't read the pages in “scan.pdf”. It was sent as a file instead.")
    }

    @Test func aFileThatCantBeReadSaysWhyWhenTheSystemKnows() {
        let iCloud = NSError(domain: NSCocoaErrorDomain, code: NSUbiquitousFileUnavailableError)
        #expect(Problem.attachPickFailed(iCloud).cause == "It's in iCloud and didn't download.")
        let denied = NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)
        #expect(Problem.attachUnreadable(name: "notes.txt", error: denied).cause == "“notes.txt” couldn't be read. Hermes isn't allowed to read it.")
        #expect(Problem.attachUnreadable(name: "notes.txt", error: denied).detail == Problem.Detail(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError))
        #expect(Problem.attachUnreadable(name: "notes.txt", error: URLError(.timedOut)).cause == "“notes.txt” couldn't be read.")
        #expect(Problem.attachPickFailed(nil).cause == "What you picked couldn't be opened.")
    }

    @Test func theAlertMessageListsEachRefusalOnItsOwnLine() {
        let message = Problem.attachMessage([Problem.attachNoPictures(), Problem.attachTooLarge(name: "a.mov")])
        let lines = message.split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines.first == "This chat can't send pictures. Turn on Bot Mode to send them.")
    }

    // MARK: Preview and Bot Screen (§10.3)

    @Test func aPreviewThatFailsNamesThePagesHost() {
        let problem = Problem.previewLoad(URLError(.cannotFindHost), host: "localhost", in: Self.context)
        #expect(problem.id == "insp.previewFailed")
        #expect(problem.headline == "This page didn't load")
        #expect(problem.actions == [.tryAgain, .copyDetails])
        #expect(Problem.previewBadAddress().cause == "This address can't be opened.")
    }

    @Test func theRestartFallbackOffersTheTryAgainItsFixNames() {
        let problem = Problem.previewRestart(URLError(.timedOut), in: Self.context)
        #expect(problem.id == "insp.previewRestart")
        #expect(problem.fix.first?.contains("Try Again") == true)
        #expect(problem.actions == [.tryAgain, .copyDetails])
    }

    @Test func theScreensCloseCodesSayWhoOrWhatStoppedIt() {
        let taken = Problem.screenCloseCode(4000, in: Self.context)
        #expect(taken.headline == "Someone else took control of the screen")
        #expect(taken.actions == [.tryAgain])

        let refused = Problem.screenCloseCode(4403, in: Self.context)
        #expect(refused.tone == .refusal)
        #expect(refused.headline == "Studio doesn't allow viewing its screen from here")
        #expect(!refused.actions.contains(.tryAgain))
        #expect(refused.detail == Problem.Detail(domain: "WebSocket", code: 4403))

        #expect(Problem.screenCloseCode(1006, in: Self.context).headline == "The screen disconnected")
        #expect(Problem.screenClosed(reason: "The screen closed the connection.\nmore").cause == "The screen closed the connection.")
        #expect(Problem.screenWithoutBotMode(in: Self.context).cause == "Bot Mode isn't connected to Studio.")
        #expect(Problem.screenNotOpened(in: Self.context).cause == "Studio didn't open the screen.")
    }

    @Test func startAndLeaseFailuresUseHermessWords() {
        let start = Problem.screenStart(BackendClient.Failure.http(500, "Xvnc is not installed"), in: Self.context)
        #expect(start.headline == "The screen didn't start")
        #expect(start.cause == "Xvnc is not installed.")
        let lease = Problem.screenLease(BackendClient.Failure.http(409, "Lease held by another viewer"), taking: true, in: Self.context)
        #expect(lease.headline == "Couldn't take control")
        #expect(Problem.screenLease(URLError(.timedOut), taking: false, in: Self.context).headline == "Couldn't hand it back")
    }
}
