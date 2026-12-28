import SwiftUI

/// What can be done with the picked songs: the queue's bar, and an album's or a playlist's. An
/// action with nothing behind it is left out.
struct SongSelectionBar: View {
    let enabled: Bool
    var color: Color = .white
    var onPlaylist: (() -> Void)?
    var onRemove: (() -> Void)?
    var onDownload: (() -> Void)?

    var body: some View {
        HStack(spacing: 0) {
            if let onPlaylist {
                item(symbol: AppSymbol.plus, label: L10n.queueAddToPlaylist, identifier: "selection.playlist", action: onPlaylist)
            }
            if let onRemove {
                item(symbol: "trash", label: L10n.queueSelectionRemove, identifier: "selection.remove", action: onRemove)
            }
            if let onDownload {
                item(symbol: AppSymbol.download, label: L10n.queueDownload, identifier: "selection.download", action: onDownload)
            }
        }
        // Capped so the actions stay grouped on an iPad.
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 4)
        .padding(.vertical, 6)
    }

    private func item(symbol: String, label: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.title3)
                Text(label)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(color)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.38)
        .accessibilityIdentifier(identifier)
    }
}
