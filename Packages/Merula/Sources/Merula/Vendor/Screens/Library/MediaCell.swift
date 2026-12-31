import SahraCore
import SwiftUI

/// A title in a grid or shelf.
struct MediaCell: View {
    let item: MediaItem
    var isSelected: Bool?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Artwork(item: item)
                    .aspectRatio(item.isAudio ? 1 : 16 / 9, contentMode: .fit)
                    .overlay(alignment: .bottomTrailing) { badge }
                    .overlay(alignment: .bottom) {
                        if item.isInProgress { ProgressLine(value: item.progress).padding(10) }
                    }
                    .overlay(alignment: .topTrailing) { mark }
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.thumbnail, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: Theme.Radius.thumbnail, style: .continuous)
                            .strokeBorder(isSelected == true ? Theme.Colors.accent : Theme.Colors.hairline, lineWidth: isSelected == true ? 3 : 0.5)
                    }
                    .opacity(item.isMissing ? 0.45 : 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.headline).font(Theme.Fonts.itemTitle).foregroundStyle(Theme.Colors.primaryText).lineLimit(2)
                    if let line = item.isMissing ? String(here: "File not found") : item.caption {
                        Text(line).font(Theme.Fonts.detail).foregroundStyle(Theme.Colors.secondaryText).lineLimit(1)
                    }
                }
                .multilineTextAlignment(.leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .hoverEffect(.lift)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.spokenLabel)
        .accessibilityAddTraits(isSelected == true ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("item.\(item.fileName)")
        .itemActions(item)
    }

    @ViewBuilder private var badge: some View {
        if let text = item.durationText, !item.isInProgress, !item.isAudio {
            Text(text).font(.caption2.weight(.semibold)).monospacedDigit().foregroundStyle(.white)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .padding(7)
        }
    }

    @ViewBuilder private var mark: some View {
        if let isSelected {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title3).foregroundStyle(isSelected ? Theme.Colors.onAccent : .white, isSelected ? Theme.Colors.beak : .black.opacity(0.4))
                .padding(8)
        } else if item.isWatched {
            Image(systemName: "checkmark").font(.caption2.weight(.bold)).foregroundStyle(.white)
                .padding(6).background(.black.opacity(0.62), in: Circle()).padding(7)
        }
    }
}

/// The same title as a row.
struct MediaRow: View {
    let item: MediaItem
    var isSelected: Bool?
    let action: () -> Void
    @ScaledMetric(relativeTo: .body) private var height = 62.0

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.m) {
                if let isSelected {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle").font(.title3)
                        .foregroundStyle(isSelected ? Theme.Colors.accent : Theme.Colors.secondaryText)
                }
                Artwork(item: item, pixels: 360)
                    .frame(width: item.isAudio ? min(height, 90) : min(height, 90) * 16 / 9, height: min(height, 90))
                    .overlay(alignment: .bottom) { if item.isInProgress { ProgressLine(value: item.progress).padding(6) } }
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .opacity(item.isMissing ? 0.45 : 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.headline).font(.body.weight(.medium)).foregroundStyle(Theme.Colors.primaryText).lineLimit(2)
                    Text([item.isMissing ? String(here: "File not found") : item.caption, item.isInProgress ? item.remainingText : item.durationText]
                        .compactMap { $0 }.joined(separator: "  ·  "))
                        .font(Theme.Fonts.detail).foregroundStyle(Theme.Colors.secondaryText).lineLimit(1)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if item.isWatched { Image(systemName: "checkmark").font(.footnote.weight(.semibold)).foregroundStyle(Theme.Colors.secondaryText) }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.99))
        .hoverEffect(.highlight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.spokenLabel)
        .accessibilityAddTraits(isSelected == true ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("item.\(item.fileName)")
        .itemActions(item)
    }
}

/// Titles in the layout the person chose.
struct MediaCollection: View {
    let items: [MediaItem]
    let usesGrid: Bool
    var selection: Set<UUID>?
    let action: (MediaItem) -> Void
    @Environment(\.horizontalSizeClass) private var widthClass
    @ScaledMetric(relativeTo: .body) private var compactWidth = 158.0
    @ScaledMetric(relativeTo: .body) private var regularWidth = 220.0

    var body: some View {
        if usesGrid {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: widthClass == .regular ? regularWidth : compactWidth), spacing: 14, alignment: .top)], spacing: 22) {
                ForEach(items) { item in
                    MediaCell(item: item, isSelected: selection.map { $0.contains(item.id) }) { action(item) }.transition(.opacity.combined(with: .scale(scale: 0.94)))
                }
            }
        } else {
            LazyVStack(spacing: 0) {
                ForEach(items) { item in
                    MediaRow(item: item, isSelected: selection.map { $0.contains(item.id) }) { action(item) }.transition(.opacity)
                    if item.id != items.last?.id { Rectangle().fill(Theme.Colors.hairline).frame(height: 0.5) }
                }
            }
        }
    }
}
