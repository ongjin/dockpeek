import SwiftUI

/// Layout numbers shared by the card row and the code that sizes thumbnails to fit the screen.
struct PreviewMetrics {
    static let outerPadding: CGFloat = 16
    static let cardPadding: CGFloat = 6
    static let cardSpacing: CGFloat = 12
    static let thumbnailAspect: CGFloat = 0.625
    /// Keep cards readable and scroll the row if the minimum won't fit.
    static let minThumbnailSize: CGFloat = 80

    let thumbnailSize: CGFloat
    let scale: CGFloat
    let availableWidth: CGFloat

    init(preferred: CGFloat, count: Int, available: CGFloat, scale: CGFloat) {
        self.thumbnailSize = Self.fittedThumbnailSize(preferred: preferred, count: count, available: available)
        self.availableWidth = available
        self.scale = scale
    }

    func scrollWidth(count: Int) -> CGFloat? {
        guard Self.rowWidth(count: count, thumbnailSize: thumbnailSize) > availableWidth else { return nil }
        return availableWidth - Self.outerPadding * 2
    }

    /// Only the capture queue follows the pointer. The row keeps its stable order.
    func captureOrder(count: Int, nearX: CGFloat) -> [Int] {
        let card = thumbnailSize + 2 * Self.cardPadding
        let step = card + Self.cardSpacing
        let firstCenter = Self.outerPadding + card / 2
        let visible = (0..<count).prefix { firstCenter + CGFloat($0) * step <= availableWidth - Self.outerPadding }
        let target = (nearX - firstCenter) / step
        let nearest = visible.sorted { abs(CGFloat($0) - target) < abs(CGFloat($1) - target) }
        return nearest + Array(visible.count..<count)
    }

    /// Width of a row of `count` cards.
    static func rowWidth(count: Int, thumbnailSize: CGFloat) -> CGFloat {
        let cards = CGFloat(count) * (thumbnailSize + cardPadding * 2)
        let gaps = CGFloat(max(0, count - 1)) * cardSpacing
        return cards + gaps + outerPadding * 2
    }

    /// The preferred thumbnail size, or the largest smaller one at which `count` cards fit in
    /// `available` width. Without this a many-window app pushes cards off the screen.
    static func fittedThumbnailSize(preferred: CGFloat, count: Int, available: CGFloat) -> CGFloat {
        guard count > 0, rowWidth(count: count, thumbnailSize: preferred) > available else { return preferred }

        let gaps = CGFloat(count - 1) * cardSpacing
        let perCard = (available - outerPadding * 2 - gaps) / CGFloat(count) - cardPadding * 2
        return min(preferred, max(minThumbnailSize, perCard.rounded(.down)))
    }
}

struct PreviewContentView: View {
    let windows: [WindowInfo]
    let metrics: PreviewMetrics
    private var thumbnailSize: CGFloat { metrics.thumbnailSize }
    let showTitles: Bool
    let backgroundOpacity: CGFloat
    let useAccentTint: Bool
    let onSelect: (WindowInfo) -> Void
    let onClose: (WindowInfo) -> Void
    let onSnap: (WindowInfo, SnapPosition) -> Void
    let onDismiss: () -> Void
    let onHoverWindow: (WindowInfo?) -> Void
    @ObservedObject var navState: PreviewNavState

    @State private var hoveredID: CGWindowID?
    @State private var closeHoveredID: CGWindowID?

    // The normal close button (including its hover effect) and snap bar
    // together need 65pt of height. Keep their hit areas separate on short cards.
    private var compactControls: Bool {
        thumbnailSize * PreviewMetrics.thumbnailAspect < 65
    }

    private var highlightedID: CGWindowID? {
        let index = navState.selectedIndex
        return windows.indices.contains(index) ? windows[index].id : hoveredID
    }

    var body: some View {
        visibleCards
            .onChange(of: highlightedID) { _, id in
                onHoverWindow(windows.first { $0.id == id })
            }
            .padding(PreviewMetrics.outerPadding)
            .background(
                VisualEffectBlur(material: .hudWindow, blendingMode: .behindWindow)
                    .opacity(backgroundOpacity)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.3), radius: 20, y: 8)
    }

    @ViewBuilder
    private var visibleCards: some View {
        if let width = metrics.scrollWidth(count: windows.count) {
            ScrollViewReader { reader in
                ScrollView(.horizontal) { cards }
                    .frame(width: width)
                    .fixedSize(horizontal: false, vertical: true)
                    .onChange(of: navState.selectedIndex) { _, index in
                        guard windows.indices.contains(index) else { return }
                        reader.scrollTo(windows[index].id)
                    }
            }
            .id(windows.first?.ownerPID)
        } else {
            cards
        }
    }

    private var cards: some View {
        HStack(spacing: PreviewMetrics.cardSpacing) {
            ForEach(windows) { window in
                windowCard(window)
            }
        }
    }

    // MARK: - Card

    @ViewBuilder
    private func windowCard(_ w: WindowInfo) -> some View {
        let highlighted = highlightedID == w.id

        VStack(spacing: 4) {
            ThumbnailView(window: w)
                .frame(width: thumbnailSize, height: thumbnailSize * PreviewMetrics.thumbnailAspect)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            highlightBorderColor(highlighted: highlighted),
                            lineWidth: highlighted ? 2 : 0.5
                        )
                )
                .overlay(alignment: .topLeading) {
                    if highlighted {
                        let closeHovered = closeHoveredID == w.id
                        Button {
                            onClose(w)
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(closeHovered ? Color.red : Color.black.opacity(0.6))
                                    .frame(width: 22, height: 22)
                                Image(systemName: "xmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.white)
                            }
                            .scaleEffect(closeHovered && !compactControls ? 1.2 : 1.0)
                            .animation(.easeOut(duration: 0.12), value: closeHovered)
                        }
                        .buttonStyle(.plain)
                        .onHover { over in
                            closeHoveredID = over ? w.id : nil
                        }
                        .padding(compactControls ? 2 : 6)
                        .transition(.opacity)
                    }
                }
                .overlay(alignment: .bottom) {
                    if highlighted {
                        HStack(spacing: compactControls ? 2 : 6) {
                            snapButton(icon: "rectangle.lefthalf.filled", position: .left, window: w)
                            snapButton(icon: "rectangle.inset.filled", position: .fill, window: w)
                            snapButton(icon: "rectangle.righthalf.filled", position: .right, window: w)
                        }
                        .padding(compactControls ? 2 : 4)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 6))
                        .padding(.bottom, compactControls ? 2 : 6)
                        .transition(.opacity)
                    }
                }

            if showTitles {
                Text(w.displayTitle)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: thumbnailSize)
                    .foregroundColor(.primary)
            }

            if w.isMinimized {
                Text(L10n.minimized)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .padding(PreviewMetrics.cardPadding)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(highlighted ? Color.white.opacity(0.1) : Color.clear)
        )
        .onHover { over in
            if over {
                hoveredID = w.id
                navState.selectedIndex = -1
            } else if hoveredID == w.id {
                hoveredID = nil
            }
        }
        .onTapGesture { onSelect(w) }
        .accessibilityLabel(w.displayTitle)
    }

    private func highlightBorderColor(highlighted: Bool) -> Color {
        guard highlighted else { return Color.white.opacity(0.08) }
        return useAccentTint ? .accentColor : .white.opacity(0.85)
    }

    @ViewBuilder
    private func snapButton(icon: String, position: SnapPosition, window: WindowInfo) -> some View {
        Button {
            onSnap(window, position)
        } label: {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.9))
                .frame(width: compactControls ? 22 : 24, height: 20)
        }
        .buttonStyle(.plain)
    }
}

// Observe each bitmap separately so arriving images don't rebuild the row.
private struct ThumbnailView: View {
    let window: WindowInfo

    var body: some View {
        if let img = window.thumbnail {
            Image(nsImage: img)
                .resizable()
                .aspectRatio(contentMode: .fit)
        } else {
            Rectangle()
                .fill(Color.gray.opacity(0.2))
                .overlay(
                    Image(systemName: "macwindow")
                        .font(.title2)
                        .foregroundColor(.secondary)
                )
        }
    }
}

// MARK: - NSVisualEffectView bridge

struct VisualEffectBlur: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blendingMode
        v.state = .active
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = material
        v.blendingMode = blendingMode
    }
}
