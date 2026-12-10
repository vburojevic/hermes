import SwiftUI

/// A problem that went away by itself (`recoveredToast`, `docs/errors.md` §2.1): "Back online ·
/// sent 2 messages", on one glass capsule at the foot of the screen. It stays 4 s, a tap
/// dismisses it, VoiceOver reads it out, and under Reduce Motion it fades in place.
struct ProblemToast: ViewModifier {
    @Binding var text: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let text {
                Label {
                    Text(text)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                        .lineLimit(2)
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Theme.success)
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 40)
                .padding(.vertical, 2)
                .glassEffect(.regular, in: Capsule())
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                .task(id: text) {
                    AccessibilityNotification.Announcement(text).post()
                    guard (try? await Task.sleep(for: .seconds(4))) != nil else { return }
                    withAnimation(Theme.snappy) { self.text = nil }
                }
                .onTapGesture { withAnimation(Theme.snappy) { self.text = nil } }
                .accessibilityAddTraits(.isButton)
                .accessibilityHint(Text("Dismisses the notice"))
            }
        }
        .animation(Theme.snappy, value: text)
    }
}

extension View {
    func problemToast(_ text: Binding<String?>) -> some View {
        modifier(ProblemToast(text: text))
    }
}
