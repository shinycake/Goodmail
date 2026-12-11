import MailCore
import SwiftUI

/// The conversations a suggestion takes, every one checked, for the reader to leave any out and pick what to do,
/// starting from what's suggested, before one button does it to the rest. Not Now puts the whole suggestion aside.
struct SuggestionReview: View {
    let suggestion: InboxSuggestion
    /// Does the action picked to the conversations still checked.
    let act: (InboxSuggestion.Action, Set<ThreadSummary.ID>) -> Void
    let notNow: () -> Void
    let close: () -> Void
    @State private var included: Set<ThreadSummary.ID>
    @State private var action: InboxSuggestion.Action

    init(
        suggestion: InboxSuggestion, act: @escaping (InboxSuggestion.Action, Set<ThreadSummary.ID>) -> Void,
        notNow: @escaping () -> Void, close: @escaping () -> Void
    ) {
        self.suggestion = suggestion
        self.act = act
        self.notNow = notNow
        self.close = close
        _included = State(initialValue: Set(suggestion.members.map(\.id)))
        _action = State(initialValue: suggestion.action)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker(selection: $action) {
                        ForEach(suggestion.actions, id: \.self) { action in
                            Label(action.name, systemImage: action.symbol).tag(action)
                        }
                    } label: {
                        Text(SuggestionText.action)
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("suggestion-action")
                }
                Section {
                    ForEach(suggestion.members) { thread in
                        MemberRow(thread: thread, isIncluded: included.contains(thread.id)) {
                            if included.contains(thread.id) {
                                included.remove(thread.id)
                            } else {
                                included.insert(thread.id)
                            }
                        }
                    }
                } header: {
                    Label(suggestion.suggestedBy, systemImage: suggestion.symbol)
                } footer: {
                    Text(suggestion.subtitle)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(suggestion.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // The title takes two lines rather than be cut short beside Cancel, as a sender's name can be long.
                ToolbarItem(placement: .principal) {
                    Text(suggestion.title)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .accessibilityAddTraits(.isHeader)
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button(SuggestionText.cancel, action: close)
                        .keyboardShortcut(.cancelAction)
                }
            }
            .safeAreaInset(edge: .bottom) { buttons }
        }
    }

    private var buttons: some View {
        VStack(spacing: 8) {
            Button(role: action == .delete ? .destructive : nil) {
                act(action, included)
            } label: {
                Text(action.title(count: included.count))
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(included.isEmpty)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("suggestion-act")
            Button(SuggestionText.notNow, action: notNow)
                .padding(.vertical, 6)
                .accessibilityIdentifier("suggestion-not-now")
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background(.bar)
    }
}

/// One conversation of the suggestion, with a check that says whether the action takes it.
private struct MemberRow: View {
    let thread: ThreadSummary
    let isIncluded: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 12) {
                Image(systemName: isIncluded ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isIncluded ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(thread.sender.displayName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(thread.date, format: Self.dateFormat(thread.date))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Text(thread.subject)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(isIncluded ? SuggestionText.included : SuggestionText.leftOut))
        .accessibilityAddTraits(.isToggle)
    }

    /// The day a conversation's last message came, with its year when that isn't this one.
    private static func dateFormat(_ date: Date) -> Date.FormatStyle {
        let day = Date.FormatStyle.dateTime.month(.abbreviated).day()
        return Calendar.current.isDate(date, equalTo: .now, toGranularity: .year) ? day : day.year()
    }
}
