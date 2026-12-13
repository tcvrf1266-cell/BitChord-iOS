import SwiftUI

/// What an ⓘ explains: a line or two for everyone, and optionally a fuller explanation for
/// someone who has never used the feature (what it does, when to use it, what it costs).
struct InfoText: Equatable, Sendable {
    var title: String
    var summary: String
    var details: String?
    /// The one-line description a Settings row used to show under its title, shown first here
    /// now that the row leaves it out (the listener asked for the rows to carry titles only).
    var brief: String? = nil
    /// The app's advice on when to keep it on or off (Settings rows only).
    var tip: String? = nil
}

/// A small ⓘ beside a setting or a step. A tap opens its explanation in a sheet: the short one
/// first, the detailed one under it.
struct InfoButton: View {
    let info: InfoText
    @State private var showing = false

    init(_ info: InfoText) {
        self.info = info
    }

    init(title: String, summary: String, details: String? = nil, brief: String? = nil, tip: String? = nil) {
        info = InfoText(title: title, summary: summary, details: details, brief: brief, tip: tip)
    }

    var body: some View {
        Button {
            showing = true
        } label: {
            Image(systemName: "info.circle")
                .font(.body)
                .foregroundStyle(.tint)
                .frame(minWidth: 30, minHeight: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(L10n.infoAbout(info.title))
        .sheet(isPresented: $showing) {
            InfoSheet(info: info)
                .oledSheetBackground()
        }
    }
}

/// The explanation an ⓘ opens.
struct InfoSheet: View {
    let info: InfoText
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let brief = info.brief, !brief.isEmpty, brief != info.summary {
                        Text(brief)
                            .font(.headline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(info.summary)
                        .font(.body)
                        .fixedSize(horizontal: false, vertical: true)
                    if let details = info.details, !details.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Label(L10n.infoInDetail, systemImage: "text.book.closed")
                                .font(.headline)
                            Text(details)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    if let tip = info.tip, !tip.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(L10n.infoOurAdvice, systemImage: "lightbulb")
                                .font(.headline)
                                .foregroundStyle(.tint)
                            Text(tip)
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle(info.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.done) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
