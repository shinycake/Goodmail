import MailCore
import SwiftUI

/// The row at the top of the Inbox that offers one batch suggestion: what it does and why, marked with whose choice
/// it was, with how many more wait behind it. A tap opens the conversations to review; Not Now puts it aside.
struct SuggestionRow: View {
    let shelf: SuggestionShelf
    /// Opens the review of a suggestion's conversations.
    let review: (InboxSuggestion) -> Void
    let notNow: (InboxSuggestion) -> Void

    var body: some View {
        if case .offering(let suggestion, let more) = shelf {
            SuggestionCard(
                suggestion: suggestion, more: more, review: { review(suggestion) }, notNow: { notNow(suggestion) })
        }
    }
}

/// One suggestion's card: only what it shows, so it redraws when the suggestion does.
private struct SuggestionCard: View {
    let suggestion: InboxSuggestion
    let more: Int
    let review: () -> Void
    let notNow: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var symbolSize = 34

    var body: some View {
        HStack(spacing: 4) {
            Button(action: review) {
                HStack(spacing: 12) {
                    Image(systemName: suggestion.symbol)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tint)
                        .frame(width: symbolSize, height: symbolSize)
                        .background(.tint.opacity(0.14), in: .circle)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(suggestion.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(suggestion.subtitle)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if more > 0 {
                        Text(SuggestionText.moreBadge(more))
                            .font(.footnote.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: .capsule)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                Text(verbatim: "\(suggestion.suggestedBy). \(suggestion.title). \(suggestion.subtitle)")
            )
            .accessibilityValue(more > 0 ? Text(SuggestionText.more(more)) : Text(verbatim: ""))
            .accessibilityHint(Text(SuggestionText.reviewHint))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: Text(SuggestionText.notNow), notNow)
            .accessibilityIdentifier("inbox-suggestion")
            Menu {
                Button(SuggestionText.notNow, systemImage: "clock.arrow.circlepath", action: notNow)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityLabel(Text(SuggestionText.options))
            .accessibilityIdentifier("inbox-suggestion-options")
        }
        .padding(.vertical, 10)
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 14))
        .hoverEffect(.highlight)
        .contextMenu {
            Button(SuggestionText.notNow, systemImage: "clock.arrow.circlepath", action: notNow)
        }
    }
}
