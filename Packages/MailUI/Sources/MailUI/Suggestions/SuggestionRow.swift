import MailCore
import SwiftUI

/// The row at the top of the Inbox that offers one batch suggestion: what it does and why, marked with whose choice
/// it was, with how many more wait behind it. A tap opens the conversations to review; Not Now puts it aside.
/// The suggestion a list shows above its rows, for its row to follow.
@Observable final class ShownSuggestion {
    var shelf = SuggestionShelf.hidden
}

struct SuggestionRow: View {
    let shown: ShownSuggestion
    /// Opens the review of a suggestion's conversations.
    let review: (InboxSuggestion) -> Void
    let notNow: (InboxSuggestion) -> Void

    var body: some View {
        switch shown.shelf {
        case .hidden: EmptyView()
        case .clear: NothingToClear()
        case .offering(let suggestion, let more):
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
        HStack(alignment: typeSize.isAccessibilitySize ? .top : .center, spacing: 4) {
            Button(action: review) {
                // At the largest text sizes the words take the whole width, and the symbol steps aside.
                HStack(spacing: 12) {
                    if !typeSize.isAccessibilitySize { symbol }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(suggestion.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(uiColor: .label))
                        Text(suggestion.subtitle)
                            .font(.footnote)
                            .foregroundStyle(Color(uiColor: .secondaryLabel))
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                        if typeSize.isAccessibilitySize, more > 0 { badge }
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if !typeSize.isAccessibilitySize, more > 0 { badge }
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
                    .foregroundStyle(Color(uiColor: .secondaryLabel))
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

    private var symbol: some View {
        Image(systemName: suggestion.symbol)
            .font(.body.weight(.semibold))
            .foregroundStyle(.tint)
            .frame(width: symbolSize, height: symbolSize)
            .background(.tint.opacity(0.14), in: .circle)
            .accessibilityHidden(true)
    }

    private var badge: some View {
        Text(SuggestionText.moreBadge(more))
            .font(.footnote.weight(.semibold).monospacedDigit())
            .foregroundStyle(Color(uiColor: .secondaryLabel))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(.quaternary, in: .capsule)
    }
}

/// The card's place when there's nothing to clear out: quiet, with nothing to tap.
private struct NothingToClear: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var symbolSize = 34

    var body: some View {
        HStack(spacing: 12) {
            if !typeSize.isAccessibilitySize {
                Image(systemName: "sparkles")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .secondaryLabel))
                    .frame(width: symbolSize, height: symbolSize)
                    .background(Color(uiColor: .tertiarySystemFill), in: .circle)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(SuggestionText.nothingToClear)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .label))
                // At the largest text sizes the title alone says it, so the card doesn't take the screen.
                if !typeSize.isAccessibilitySize {
                    Text(SuggestionText.nothingToClearHint)
                        .font(.footnote)
                        .foregroundStyle(Color(uiColor: .secondaryLabel))
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("inbox-suggestion-clear")
    }
}
