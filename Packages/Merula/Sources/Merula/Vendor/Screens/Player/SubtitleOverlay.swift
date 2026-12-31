import SahraCore
import SwiftUI

/// Draws the captions. One look for every source: files, tracks inside the video and online subtitles.
struct SubtitleOverlay: View {
    let controlsVisible: Bool
    @Environment(PlaybackCenter.self) private var player
    @Environment(Preferences.self) private var preferences

    var body: some View {
        GeometryReader { proxy in
            let style = preferences.subtitles
            let picture = pictureFrame(in: proxy.size)
            let size = fontSize(in: proxy.size) * style.size
            ZStack {
                ForEach(player.subtitles.visible + player.subtitles.secondVisible.filter(\.isPicture)) { caption in
                    if case .picture(let image) = caption.content { pictureCaption(image, in: picture) }
                }
                ForEach(player.subtitles.visible.filter(\.isPlaced)) { caption in
                    if case .text(let runs, let placement?) = caption.content { placed(runs, placement, size: size, in: picture) }
                }
                VStack(spacing: size * 0.18) {
                    // The second language is smaller and sits above, so the main one keeps its place.
                    ForEach(player.subtitles.secondVisible.filter { !$0.isPicture }) { caption in line(caption, size: size * 0.8, style: style).opacity(0.9) }
                    ForEach(player.subtitles.visible.filter { !$0.isPlaced && !$0.isPicture }) { caption in line(caption, size: size, style: style) }
                }
                .frame(maxWidth: min(proxy.size.width * 0.9, 1100))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, bottomInset(in: proxy, picture: picture, style: style))
                .animation(Motion.standard, value: controlsVisible)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(player.subtitles.visible.compactMap(\.plainText).joined(separator: " "))
        .accessibilityHidden(player.subtitles.visible.isEmpty)
    }

    private func line(_ caption: DisplayedCaption, size: CGFloat, style: SubtitlePreferences) -> some View {
        Group {
            if case .text(let runs, _) = caption.content { CaptionLabel(runs: runs, size: size, style: style) }
        }
    }

    private func placed(_ runs: [CaptionRun], _ placement: CaptionPlacement, size: CGFloat, in picture: CGRect) -> some View {
        let column = (placement.alignment - 1) % 3, row = (placement.alignment - 1) / 3
        let anchor = UnitPoint(x: [0, 0.5, 1][column], y: [1, 0.5, 0][row])
        let x = placement.x ?? [0.05, 0.5, 0.95][column], y = placement.y ?? [0.93, 0.5, 0.07][row]
        let point = CGPoint(x: picture.minX + picture.width * x, y: picture.minY + picture.height * y)
        return CaptionLabel(runs: runs, size: size * 0.9, style: preferences.subtitles)
            .frame(maxWidth: picture.width * 0.8)
            .fixedSize(horizontal: false, vertical: true)
            .alignmentGuide(.leading) { $0.width * anchor.x }
            .alignmentGuide(.top) { $0.height * anchor.y }
            .frame(width: 0, height: 0, alignment: .topLeading)
            .position(point)
    }

    private func pictureCaption(_ caption: CaptionPicture, in picture: CGRect) -> some View {
        Image(decorative: caption.image, scale: 1).resizable()
            .frame(width: picture.width * caption.frame.width, height: picture.height * caption.frame.height)
            .position(x: picture.minX + picture.width * caption.frame.midX, y: picture.minY + picture.height * caption.frame.midY)
    }

    /// Where the picture really is, without the bars around it.
    private func pictureFrame(in size: CGSize) -> CGRect {
        guard player.fit != .stretch, let picture = player.pictureSize, picture.width > 0, picture.height > 0 else { return CGRect(origin: .zero, size: size) }
        let ratios = (size.width / picture.width, size.height / picture.height)
        let scale = player.fit == .fill ? max(ratios.0, ratios.1) : min(ratios.0, ratios.1)
        let shown = CGSize(width: picture.width * scale, height: picture.height * scale)
        return CGRect(x: (size.width - shown.width) / 2, y: (size.height - shown.height) / 2, width: shown.width, height: shown.height)
    }

    /// Readable at arm's length on a phone and from the sofa on an iPad.
    private func fontSize(in size: CGSize) -> CGFloat {
        let short = min(size.width, size.height)
        return size.height > size.width ? min(max(short * 0.050, 17), 34) : min(max(short * 0.056, 19), 44)
    }

    private func bottomInset(in proxy: GeometryProxy, picture: CGRect, style: SubtitlePreferences) -> CGFloat {
        let size = proxy.size
        let isPortrait = size.height > size.width
        // In portrait the lines hang under the picture's lower edge, close to the action.
        let base = isPortrait ? max(size.height - picture.maxY - 70, 24) : max(size.height * style.height, 14)
        let clearance: CGFloat = isPortrait ? 190 : 128
        return controlsVisible ? max(base, clearance) : base
    }
}

private extension DisplayedCaption {
    var isPicture: Bool { if case .picture = content { true } else { false } }
    var isPlaced: Bool { if case .text(_, let placement?) = content { !placement.isDefault } else { false } }
    var plainText: String? { if case .text(let runs, _) = content { runs.map(\.text).joined() } else { nil } }
}

/// Text with an outline that stays readable on snow and at night.
struct CaptionLabel: View {
    let runs: [CaptionRun]
    let size: CGFloat
    let style: SubtitlePreferences

    var body: some View {
        let plain = runs.map(\.text).joined()
        let isRightToLeft = TextDirection.isRightToLeft(plain)
        ZStack {
            if style.backgroundOpacity < 0.35 {
                ForEach(0..<8, id: \.self) { step in
                    let angle = Double(step) / 8 * 2 * .pi
                    text(color: .black).offset(x: cos(angle) * size * 0.055, y: sin(angle) * size * 0.055)
                }
            }
            text(color: nil)
        }
        .shadow(color: .black.opacity(style.backgroundOpacity < 0.35 ? 0.55 : 0), radius: size * 0.12, y: size * 0.04)
        .padding(.horizontal, size * 0.4)
        .padding(.vertical, size * 0.12)
        .background(.black.opacity(style.backgroundOpacity), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
        .environment(\.layoutDirection, isRightToLeft ? .rightToLeft : .leftToRight)
        .dynamicTypeSize(.large)
    }

    private func text(color: Color?) -> some View {
        Text(attributed(color: color)).multilineTextAlignment(.center).lineSpacing(size * 0.06).fixedSize(horizontal: false, vertical: true)
    }

    private func attributed(color: Color?) -> AttributedString {
        runs.reduce(into: AttributedString()) { result, run in
            var part = AttributedString(run.text)
            var font = Font.system(size: size * run.scale, weight: run.bold ? .bold : style.isBold ? .semibold : .regular)
            if run.italic { font = font.italic() }
            part.font = font
            if run.underline { part.underlineStyle = .single }
            if run.strikethrough { part.strikethroughStyle = .single }
            part.foregroundColor = color ?? run.color.map { Color(red: Double($0.red) / 255, green: Double($0.green) / 255, blue: Double($0.blue) / 255) } ?? style.tint.color
            result.append(part)
        }
    }
}
