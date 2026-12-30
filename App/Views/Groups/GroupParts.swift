import HermesKit
import HermesPush
import SwiftUI

// The pieces of a group chat (`blocks/groups.elyx`).

/// Two member faces overlapping, a sliver of space cut around the front one along its own outline
/// (`groupAvatar`), so it reads on any row, selected or not; or the room's own picture
/// (`groupAvatarPicture`).
struct GroupAvatar: View {
    var front: BotAppearance?
    var back: BotAppearance?
    var picture: PlatformImage?
    var size: CGFloat = 40

    var body: some View {
        Group {
            if let picture {
                Image(platformImage: picture)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            } else {
                ZStack(alignment: .topLeading) {
                    if let back {
                        BotFace(appearance: back, size: size * 0.65)
                            .offset(x: size * 0.35)
                    }
                    if let front {
                        FaceHalo(appearance: front, size: size * 0.65, width: 5)
                            .offset(y: size * 0.3)
                            .blendMode(.destinationOut)
                        BotFace(appearance: front, size: size * 0.65)
                            .offset(y: size * 0.3)
                    }
                }
                .compositingGroup()
                .frame(width: size, height: size, alignment: .topLeading)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A face's silhouette grown by `width` face units: what's erased around a face laid over another.
struct FaceHalo: View {
    let appearance: BotAppearance
    let size: CGFloat
    var width: CGFloat = 4

    var body: some View {
        Canvas { context, canvasSize in
            if appearance.imageURL != nil {
                // Photo faces are rounded squares (22% radius) at the top of the face box.
                let side = canvasSize.width
                let rect = CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: -width * side / 80, dy: -width * side / 80)
                context.fill(Path(roundedRect: rect, cornerRadius: side * 0.22 + width * side / 80, style: .continuous), with: .color(.black))
            } else {
                let scale = canvasSize.width / 40
                context.scaleBy(x: scale, y: scale)
                let body = FacePainter.body(appearance.shape)
                context.fill(body, with: .color(.black))
                context.stroke(body, with: .color(.black), style: StrokeStyle(lineWidth: width, lineJoin: .round))
            }
        }
        .frame(width: size, height: FacePainter.height(forWidth: size))
        .accessibilityHidden(true)
    }
}

/// Everyone in a group chat, side by side (`docs/bot-faces.md` §5.2): the member whose turn is
/// running lifts with a 4° tilt and thinks, and the others look at it. One that passed blinks and
/// looks back to centre. When a member's message hands work to another (`@handle`), the two look
/// at each other for 0.6 s, then the one receiving it starts thinking (§5.8).
struct GroupFaceStack: View {
    struct Face: Identifiable {
        let id: String
        let appearance: BotAppearance
    }

    let faces: [Face]
    var active: String?
    var passed: Set<String> = []
    var handOff: (from: String, to: String, seq: Int)?
    var size: CGFloat = 22

    @State private var lookingAtEachOther: (from: String, to: String)?
    @State private var receiving: String?
    @State private var blinks: [String: Int] = [:]
    @State private var seenHandOff: Int?

    var body: some View {
        HStack(spacing: size * 0.12) {
            ForEach(Array(faces.enumerated()), id: \.element.id) { index, face in
                let isActive = face.id == (active ?? receiving)
                BotFace(
                    appearance: face.appearance, size: size, mood: isActive ? .thinking : .idle,
                    look: look(for: index), blinks: blinks[face.id] ?? 0, dots: true
                )
                .rotationEffect(.degrees(isActive ? 4 : 0), anchor: .bottom)
                .offset(y: isActive ? -size * 0.12 : 0)
                .animation(.spring(response: 0.4, dampingFraction: 0.75), value: isActive)
            }
        }
        .onChange(of: passed) { old, new in
            for member in new.subtracting(old) { blinks[member, default: 0] += 1 }
        }
        .task(id: handOff?.seq) {
            // Only hand-offs that happen while the room is open, not the one it opened on.
            guard let seenHandOff else {
                seenHandOff = handOff?.seq ?? -1
                return
            }
            guard let handOff, handOff.seq > seenHandOff else { return }
            self.seenHandOff = handOff.seq
            lookingAtEachOther = (handOff.from, handOff.to)
            try? await Task.sleep(for: .seconds(0.6))
            guard !Task.isCancelled else { return }
            lookingAtEachOther = nil
            receiving = handOff.to
            try? await Task.sleep(for: .seconds(3))
            if receiving == handOff.to { receiving = nil }
        }
        .onChange(of: active) { if active != nil { receiving = nil } }
        .accessibilityHidden(true)
    }

    private func index(of id: String?) -> Int? {
        id.flatMap { id in faces.firstIndex { $0.id == id } }
    }

    /// Toward the face that has the floor, or at each other during a hand-off.
    private func look(for index: Int) -> CGVector? {
        let id = faces[index].id
        if let pair = lookingAtEachOther, let from = self.index(of: pair.from), let to = self.index(of: pair.to) {
            if id == pair.from { return CGVector(dx: to > from ? 1 : -1, dy: 0) }
            if id == pair.to { return CGVector(dx: from > to ? 1 : -1, dy: 0) }
        }
        if passed.contains(id) { return nil }
        guard let target = self.index(of: active ?? receiving), target != index else { return nil }
        return CGVector(dx: target > index ? 1 : -1, dy: -0.3)
    }
}

/// A member's message (`memberMessage`): face, name (with "Lead"), time, then the text.
struct MemberMessageRow: View {
    let appearance: BotAppearance?
    let name: String
    var isLead = false
    var date: Date?
    let text: String
    /// The tools the reply used, under it (`memberToolsSummary`).
    var tools: RoomTools?

    @Environment(\.widgetHost) private var widgetHost
    @AppStorage(PreferenceKey.groupBubbles) private var showsBubble = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if let appearance {
                    BotFace(appearance: appearance, size: 28)
                } else {
                    Circle().fill(Theme.surfaceRaised).frame(width: 28, height: 28)
                }
            }
            .padding(.top, 2)
            VStack(alignment: .leading, spacing: showsBubble ? 6 : 3) {
                HStack(spacing: 6) {
                    Text(name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                    if isLead {
                        TagLabel(title: String(localized: "Lead"))
                    }
                    if let date {
                        Text(date, format: .dateTime.hour().minute())
                            .font(.caption)
                            .foregroundStyle(Theme.tertiaryText)
                    }
                }
                // Members' widgets come as inline blocks the plugin wrote (`docs/widgets.md` §7).
                ReplyBody(text: text, inlineWidgets: widgetHost != nil)
                    .equatable()
                    .modifier(MemberBubble(isOn: showsBubble))
                if let tools {
                    MemberToolsDisclosure(tools: tools, name: name)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A member's words on their own surface (Settings → Chat → Bubbles in group chats). The fill is a
/// half-step off the canvas, not the person's `surface`, so tables and code inside still show.
private struct MemberBubble: ViewModifier {
    let isOn: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if isOn {
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            content
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(Theme.sidebar, in: shape)
                // On black the fill barely lifts, so the edge is stronger there.
                .overlay(shape.strokeBorder(colorScheme == .dark ? Theme.separator : Theme.hairline))
        } else {
            content
        }
    }
}

/// A member had nothing new to add this round (`memberPassed`).
struct MemberPassedRow: View {
    let appearance: BotAppearance?
    let name: String

    var body: some View {
        HStack(spacing: 8) {
            if let appearance {
                BotFace(appearance: appearance, size: 16)
            }
            Text("\(name) passed")
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
        }
        .accessibilityElement(children: .combine)
    }
}

/// "Round 2 of 3", "Room settled · 2 rounds" between turns (`roundDivider`).
struct RoundDivider: View {
    let text: String

    var body: some View {
        HStack(spacing: 12) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
            Text(text)
                .font(.caption)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize()
            Rectangle().fill(Theme.hairline).frame(height: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A member's live status in Activity (`memberStatusRow`).
struct MemberStatusRow: View {
    enum Status: Equatable {
        case replied, passed, replying, paused, waiting
        /// Its turn waits on messages it sent teammates (`bot_delivery.list`).
        case waitingOn(Int)

        var tag: (String, String, TagLabel.Style) {
            switch self {
            case .waitingOn(let count): (BotDelivery.waitingTag(count), "hourglass", .neutral)
            case .replied: (String(localized: "Replied"), "checkmark", .success)
            case .passed: (String(localized: "Passed"), "minus", .neutral)
            case .replying: (String(localized: "Replying…"), "ellipsis", .warning)
            case .paused: (String(localized: "Paused"), "pause.fill", .neutral)
            case .waiting: (String(localized: "Waiting"), "clock", .neutral)
            }
        }
    }

    let appearance: BotAppearance?
    let name: String
    var subtitle: String?
    let status: Status
    /// Toward the member that's replying (`docs/bot-faces.md` §5.2).
    var look: CGVector?

    @State private var blinks = 0

    var body: some View {
        HStack(spacing: 10) {
            if let appearance {
                BotFace(appearance: appearance, size: 30, mood: status == .replying ? .thinking : .idle, look: look, blinks: blinks)
                    .onChange(of: status) { _, new in if new == .passed { blinks += 1 } }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            Spacer(minLength: 8)
            let tag = status.tag
            TagLabel(title: tag.0, symbol: tag.1, style: tag.2)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// Pick a member (`memberPickRow`): checkbox circle, face, name, @handle and role. Manage
/// Members dims a Bot that can't be picked (`memberPickRowUnavailable`) and keeps the check, in
/// grey, on a seat that can't be cleared (`memberPickRowKept`); both say why in the caption.
struct MemberPickRow: View {
    let appearance: BotAppearance
    let name: String
    let handle: String
    var role: String?
    let isOn: Bool
    /// The line under the name, when it says more than the handle and role.
    var caption: String?
    var isDimmed = false
    var isKept = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(isKept ? Theme.tertiaryText : isOn ? Theme.primaryText : Theme.placeholderText)
                    .contentTransition(.symbolEffect(.replace))
                BotFace(appearance: appearance, size: 30)
                    .opacity(isDimmed ? 0.5 : 1)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(isDimmed ? Theme.tertiaryText : Theme.primaryText)
                    Text(caption ?? [("@" + handle), role].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(isDimmed ? Theme.tertiaryText : Theme.secondaryText)
                        .lineLimit(caption == nil ? 1 : nil)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDimmed || isKept)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Member faces side by side (`memberStack`).
struct MemberStack: View {
    let appearances: [BotAppearance]
    var size: CGFloat = 30

    var body: some View {
        HStack(spacing: -size * 0.18) {
            ForEach(Array(appearances.prefix(6).enumerated()), id: \.offset) { _, appearance in
                BotFace(appearance: appearance, size: size)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A member that asked teammates and waits on them (`botWaitingLine`): the face thinking and
/// "Ada is waiting on Ops and Research Buddy", shimmering. It takes the place of the member's
/// thinking line, so the chat still has one moving thing.
struct BotWaitingLine: View {
    let appearance: BotAppearance?
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            if let appearance {
                BotFace(appearance: appearance, size: 18, mood: .thinking)
            }
            ShimmerText(text: text)
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The tools a member's reply used (`memberToolsSummary`, `memberToolsList`, Hermes 1.0
/// `turn.tools`): "Used 3 tools · 1 failed" under the reply, which opens to one row per tool.
/// Display only: Hermes keeps no arguments or results, so nothing here opens further.
struct MemberToolsDisclosure: View {
    let tools: RoomTools
    let name: String

    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                isOpen.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "wrench.and.screwdriver")
                        .font(.system(size: 12))
                    Text(tools.summary)
                        .font(.footnote.weight(.medium))
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(Theme.tertiaryText)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tools.spokenSummary(name: name))
            .accessibilityHint("Shows the tools")
            .accessibilityValue(isOpen ? Text("Open") : Text(verbatim: ""))
            if isOpen {
                ForEach(tools.calls) { call in
                    MemberToolRow(call: call)
                }
                if let omitted = tools.omittedText {
                    Text(omitted)
                        .font(.footnote)
                        .foregroundStyle(Theme.tertiaryText)
                        .padding(.vertical, 3)
                        .accessibilityLabel(tools.spokenOmitted ?? omitted)
                }
            }
        }
        .padding(.top, 4)
    }
}

/// One tool in a reply's list (`memberToolRow`, `memberToolRowFailed`): its glyph in a small
/// circle, the step's title and how long it took. A failed one is red, as a failed step is in a
/// chat.
struct MemberToolRow: View {
    let call: RoomTools.Call

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle().fill(call.failed ? Theme.dangerTint : Theme.surface)
                Circle().strokeBorder(Theme.hairline, lineWidth: 1)
                Image(systemName: call.failed ? "xmark" : call.symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(call.failed ? Theme.danger : Theme.secondaryText)
            }
            .frame(width: 22, height: 22)
            Text(call.title)
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let detail = call.detail {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(call.failed ? Theme.danger : Theme.tertiaryText)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(call.spokenText)
    }
}

/// A message a member sent a teammate and waits on, under the sender in Activity
/// (`deliveryRow`): the teammate, what was asked, and its state. Still: the chat has the one
/// moving line.
struct DeliveryRow: View {
    let delivery: BotDelivery
    let appearance: BotAppearance?
    let name: String
    let now: Date

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let appearance {
                    BotFace(appearance: appearance, size: 22)
                } else {
                    Circle().fill(Theme.surfaceRaised).frame(width: 22, height: 22)
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                if !delivery.preview.isEmpty {
                    Text(delivery.preview)
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(2)
                }
                if let note = delivery.note(targetName: name) {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(noteColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            tag
        }
        .padding(EdgeInsets(top: 6, leading: 56, bottom: 6, trailing: 14))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var noteColor: Color {
        switch delivery.look {
        case .failed: Theme.danger
        case .mayHaveActed: Theme.caution
        default: Theme.tertiaryText
        }
    }

    @ViewBuilder
    private var tag: some View {
        let status = delivery.status(now: now)
        switch delivery.look {
        case .working: TagLabel(title: status, symbol: "clock")
        case .queued: TagLabel(title: status)
        case .needsYou: TagLabel(title: status, symbol: "hand.raised.fill", style: .warning)
        case .failed: TagLabel(title: status, style: .danger)
        case .mayHaveActed:
            // TagLabel has no caution style; this is its shape in caution colours.
            Text(status)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .foregroundStyle(Theme.caution)
                .padding(.horizontal, 7)
                .frame(minHeight: 20)
                .background(Theme.cautionTint, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }

    /// "Ops, asked: Can you confirm the backup window?, working for 2 minutes".
    private var spoken: String {
        var parts = [name]
        if !delivery.preview.isEmpty { parts.append(String(localized: "asked: \(delivery.preview)")) }
        parts.append(delivery.spokenText(targetName: name, now: now))
        if let note = delivery.note(targetName: name) { parts.append(note) }
        return parts.joined(separator: ", ")
    }
}

/// A refusal in words (Elyx `refusalRow`, no actions): a quiet card with a raised hand, the title,
/// then the reason with a bar beside it. Hermes's own words read as "Hermes said: …" to
/// VoiceOver; the app's own copy reads as itself.
struct HermesRefusalCard: View {
    let title: String
    let message: String
    var isHermesWords = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
            } icon: {
                Image(systemName: "hand.raised")
                    .foregroundStyle(Theme.secondaryText)
            }
            .accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: 10) {
                Capsule()
                    .fill(Theme.hairline)
                    .frame(width: 3)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(isHermesWords ? String(localized: "Hermes said: \(message)") : message)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 1)
        }
    }
}

/// Manage Members while Bots reply (`membersBusyNote`): Save stays off and this says why.
struct MembersBusyNote: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "hourglass")
                .font(.system(size: 17))
                .foregroundStyle(Theme.secondaryText)
            Text("Bots are replying. You can change members when the group chat is quiet.")
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 16)
        .background(Theme.sheetCell, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
