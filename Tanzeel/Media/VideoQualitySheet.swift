import SwiftUI

/// The user's pick from the quality sheet.
struct StreamChoice {
    var kind: StreamKind = .hls
    var streamURL: URL
    var headers: [String: String]
    var variant: StreamVariant
    var audioOnly: Bool
    /// File title without extension.
    var title: String
    var estimatedBytes: Int64?
    /// The alternate audio track to keep (nil = the stream's default).
    var audioTrack: StreamAudioTrack?
    /// HLS: the audio rendition playlist that goes with the chosen quality.
    var audioURL: URL?
}

/// "Download video" sheet: lists every quality of an HLS stream plus an audio-only option.
struct VideoQualitySheet: View {
    private enum Phase {
        case loading
        case failed(String)
        case protected
        case live
        case blocked
        case ready(StreamInfo)
    }

    private enum Selection: Hashable {
        case variant(String)
        case audio
    }

    private let streamURL: URL
    private let headers: [String: String]
    private let onDownload: (StreamChoice) -> Void
    private let accent = Color(red: 0.16, green: 0.84, blue: 0.80)

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var phase: Phase = .loading
    @State private var selection: Selection?
    @State private var audioTrackID: String?
    @State private var glow = false
    @FocusState private var titleFocused: Bool

    init(streamURL: URL, headers: [String: String], pageTitle: String?, onDownload: @escaping (StreamChoice) -> Void) {
        self.streamURL = streamURL
        self.headers = headers
        self.onDownload = onDownload
        _title = State(initialValue: Self.initialTitle(pageTitle: pageTitle, url: streamURL))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.top, 26)
                .padding(.horizontal, 20)

            ScrollView {
                content
                    .padding(.horizontal, 20)
                    .padding(.top, 18)
                    .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
        }
        .safeAreaInset(edge: .bottom) {
            if case .ready(let info) = phase {
                downloadButton(info: info)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .sensoryFeedback(.selection, trigger: selection)
        .task { await load() }
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(accent.opacity(0.5))
                    .frame(width: 78, height: 78)
                    .blur(radius: glow ? 24 : 12)
                    .scaleEffect(glow ? 1.18 : 0.9)
                Image(systemName: "film.stack")
                    .font(.system(size: 27, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 64, height: 64)
                    .glassEffect(.regular.tint(accent.opacity(0.55)), in: .circle)
            }
            .onAppear {
                withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { glow = true }
            }

            VStack(spacing: 4) {
                Text(tr("حفظ الوسائط", "Save media"))
                    .font(.title3.weight(.bold))
                HStack(spacing: 6) {
                    if let host = streamURL.host {
                        Label(host, systemImage: "globe")
                            .lineLimit(1)
                    }
                    if case .ready(let info) = phase, let duration = info.duration {
                        Label(TanzeelFormat.duration(duration), systemImage: "clock")
                            .transition(.opacity)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Image(systemName: "pencil")
                    .foregroundStyle(.secondary)
                TextField(tr("اسم الملف", "File name"), text: $title)
                    .focused($titleFocused)
                    .submitLabel(.done)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !title.isEmpty && titleFocused {
                    Button {
                        title = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 14)
            .frame(height: 44)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            VStack(spacing: 10) {
                ForEach(0..<4, id: \.self) { index in
                    ShimmerRow()
                        .opacity(1 - Double(index) * 0.18)
                }
            }
            .transition(.opacity)

        case .failed(let message):
            StateMessage(symbol: "wifi.exclamationmark",
                         tint: .orange,
                         title: tr("ما قدرنا نقرأ الفيديو", "Couldn't read the video"),
                         message: message) {
                Button {
                    Task { await load() }
                } label: {
                    Label(tr("إعادة المحاولة", "Try again"), systemImage: "arrow.clockwise")
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.glass)
            }

        case .protected:
            StateMessage(symbol: "lock.shield.fill",
                         tint: .red,
                         title: tr("فيديو محمي", "Protected video"),
                         message: tr("هالوسائط محمية بنظام DRM وما بينفع تنحفظ.",
                                     "This media is DRM-protected and can't be saved.")) {
                EmptyView()
            }

        case .live:
            StateMessage(symbol: "dot.radiowaves.left.and.right",
                         tint: .pink,
                         title: tr("بث مباشر", "Live stream"),
                         message: tr("البث المباشر ما بينفع ينحفظ.",
                                     "Live streams can't be saved.")) {
                EmptyView()
            }

        case .blocked:
            StateMessage(symbol: "hand.raised.fill",
                         tint: .yellow,
                         title: tr("غير مدعوم", "Not supported"),
                         message: MediaPolicy.blockedMessage) {
                EmptyView()
            }

        case .ready(let info):
            readyList(info)
        }
    }

    private func readyList(_ info: StreamInfo) -> some View {
        let videos = info.variants.filter { !$0.isAudioOnly }
        return VStack(alignment: .leading, spacing: 10) {
            if !videos.isEmpty {
                sectionTitle(tr("الجودة", "Quality"), symbol: "sparkles.tv")
                ForEach(Array(videos.enumerated()), id: \.element.id) { index, variant in
                    qualityRow(title: variant.label,
                               subtitle: subtitle(for: variant, duration: info.duration),
                               isBest: index == 0 && videos.count > 1,
                               isSelected: selection == .variant(variant.id)) {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                            selection = .variant(variant.id)
                        }
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }

            if info.audioTracks.count > 1 {
                sectionTitle(tr("لغة الصوت", "Audio track"), symbol: "globe")
                    .padding(.top, 8)
                audioTrackPicker(info.audioTracks)
            }

            if let audio = audioVariant(in: info) {
                sectionTitle(tr("الصوت", "Audio"), symbol: "waveform")
                    .padding(.top, 8)
                qualityRow(title: tr("صوت فقط", "Audio only"),
                           subtitle: audioSubtitle(for: audio, info: info),
                           isBest: false,
                           isSelected: selection == .audio,
                           symbol: "music.note") {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        selection = .audio
                    }
                }
            }
        }
    }

    private func audioTrackPicker(_ tracks: [StreamAudioTrack]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(tracks) { track in
                    let chosen = audioTrackID == track.id
                    Button {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { audioTrackID = track.id }
                    } label: {
                        HStack(spacing: 6) {
                            if chosen { Image(systemName: "checkmark") }
                            Text(track.label).lineLimit(1)
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .frame(height: 40)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.tint(chosen ? accent.opacity(0.3) : Color.clear).interactive(), in: .capsule)
                }
            }
            .padding(.horizontal, 2)
        }
        .scrollIndicators(.hidden)
        .sensoryFeedback(.selection, trigger: audioTrackID)
    }

    /// HLS: the rendition (in the quality's own AUDIO group) for the chosen language.
    private func renditionURL(for variant: StreamVariant, in info: StreamInfo) -> URL? {
        guard info.kind == .hls, let group = variant.audioGroup else { return nil }
        let inGroup = info.audioRenditions.filter { $0.group == group }
        let chosen = selectedTrack(in: info)
        let rendition = inGroup.first { $0.name == chosen?.name && $0.language == chosen?.language }
            ?? inGroup.first { chosen?.language != nil && $0.language == chosen?.language }
            ?? inGroup.first { $0.isDefault }
            ?? inGroup.first
        return rendition?.uri
    }

    private func selectedTrack(in info: StreamInfo) -> StreamAudioTrack? {
        guard !info.audioTracks.isEmpty else { return nil }
        return info.audioTracks.first { $0.id == audioTrackID } ?? info.audioTracks.first
    }

    private func sectionTitle(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
    }

    private func qualityRow(title: String,
                            subtitle: String,
                            isBest: Bool,
                            isSelected: Bool,
                            symbol: String? = nil,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(accent)
                        .frame(width: 30)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(.system(.title3, design: .rounded).weight(.bold))
                        if isBest {
                            Text(tr("الأفضل", "Best"))
                                .font(.caption2.weight(.heavy))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(accent))
                        }
                    }
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(isSelected ? accent : Color.secondary.opacity(0.5))
                    .contentTransition(.symbolEffect(.replace))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(isSelected ? accent.opacity(0.28) : Color.clear).interactive(),
                     in: .rect(cornerRadius: 20))
        .scaleEffect(isSelected ? 1 : 0.985)
    }

    private func downloadButton(info: StreamInfo) -> some View {
        let choice = makeChoice(info: info)
        return Button {
            guard let choice else { return }
            onDownload(choice)
            dismiss()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                Text(buttonTitle(for: choice))
                    .contentTransition(.opacity)
            }
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.large)
        .tint(accent)
        .disabled(choice == nil)
        .animation(.smooth(duration: 0.3), value: selection)
        .animation(.smooth(duration: 0.3), value: audioTrackID)
    }

    // MARK: - Logic

    private func load() async {
        let referer = headers.first { $0.key.caseInsensitiveCompare("Referer") == .orderedSame }?.value
        if MediaPolicy.isBlocked(streamURL) || MediaPolicy.isBlocked(referer.flatMap { URL(string: $0) }) {
            withAnimation(.smooth) { phase = .blocked }
            return
        }
        withAnimation(.smooth) { phase = .loading }
        do {
            let info = try await StreamInspector.inspect(url: streamURL, headers: headers)
            withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) {
                if info.isProtected {
                    phase = .protected
                } else if info.isLive {
                    phase = .live
                } else {
                    phase = .ready(info)
                    audioTrackID = (info.audioTracks.first { $0.isDefault } ?? info.audioTracks.first)?.id
                    if let best = info.variants.first(where: { !$0.isAudioOnly }) {
                        selection = .variant(best.id)
                    } else {
                        selection = .audio
                    }
                }
            }
        } catch {
            withAnimation(.smooth) { phase = .failed(error.localizedDescription) }
        }
    }

    /// The variant used for "Audio only": a real audio-only variant if the stream has one,
    /// otherwise the lightest video variant (its audio track is extracted after download).
    private func audioVariant(in info: StreamInfo) -> StreamVariant? {
        if info.kind == .dash, let track = selectedTrack(in: info) {
            return StreamVariant(id: track.id, url: info.masterURL, bandwidth: track.bandwidth, averageBandwidth: nil,
                                 width: nil, height: nil, codecs: track.codecs, frameRate: nil,
                                 isAudioOnly: true, label: tr("صوت", "Audio"))
        }
        let audio = info.variants.filter(\.isAudioOnly)
        if let lightest = audio.min(by: { $0.bandwidth < $1.bandwidth }) { return lightest }
        return info.variants.min { $0.bandwidth < $1.bandwidth }
    }

    private func audioEstimate(for variant: StreamVariant, info: StreamInfo) -> Int64? {
        if variant.isAudioOnly { return variant.estimatedBytes(duration: info.duration) }
        guard let duration = info.duration, duration > 0 else { return nil }
        return Int64(128_000.0 / 8 * duration) // ~128 kbps AAC
    }

    private func makeChoice(info: StreamInfo) -> StreamChoice? {
        let cleanTitle = FileNamer.sanitize(title.trimmingCharacters(in: .whitespacesAndNewlines))
        let finalTitle = cleanTitle.isEmpty ? tr("فيديو", "Video") : cleanTitle
        switch selection {
        case .audio:
            guard let audio = audioVariant(in: info) else { return nil }
            return StreamChoice(kind: info.kind, streamURL: streamURL, headers: headers, variant: audio, audioOnly: true,
                                title: finalTitle, estimatedBytes: audioEstimate(for: audio, info: info),
                                audioTrack: selectedTrack(in: info), audioURL: renditionURL(for: audio, in: info))
        case .variant(let id):
            guard let variant = info.variants.first(where: { $0.id == id }) else { return nil }
            var estimate = variant.estimatedBytes(duration: info.duration)
            if info.kind == .dash, let track = selectedTrack(in: info), let duration = info.duration, track.bandwidth > 0 {
                estimate = (estimate ?? 0) + Int64(Double(track.bandwidth) / 8 * duration)
            }
            return StreamChoice(kind: info.kind, streamURL: streamURL, headers: headers, variant: variant, audioOnly: false,
                                title: finalTitle, estimatedBytes: estimate, audioTrack: selectedTrack(in: info),
                                audioURL: renditionURL(for: variant, in: info))
        case nil:
            return nil
        }
    }

    private func buttonTitle(for choice: StreamChoice?) -> String {
        guard let choice else { return tr("اختر الجودة", "Choose a quality") }
        let quality = choice.audioOnly ? "M4A" : choice.variant.label
        var text = tr("حفظ · \(quality)", "Save · \(quality)")
        if let bytes = choice.estimatedBytes, bytes > 0 {
            text += " · ~" + TanzeelFormat.bytes(bytes)
        }
        return text
    }

    private func subtitle(for variant: StreamVariant, duration: Double?) -> String {
        var parts: [String] = []
        if let rate = Self.rateText(variant.averageBandwidth ?? variant.bandwidth) { parts.append(rate) }
        if let bytes = variant.estimatedBytes(duration: duration), bytes > 0 {
            parts.append("~" + TanzeelFormat.bytes(bytes))
        }
        if let codec = variant.codecName { parts.append(codec) }
        return parts.joined(separator: " · ")
    }

    private func audioSubtitle(for variant: StreamVariant, info: StreamInfo) -> String {
        var parts = ["M4A"]
        if let bytes = audioEstimate(for: variant, info: info), bytes > 0 {
            parts.append("~" + TanzeelFormat.bytes(bytes))
        }
        return parts.joined(separator: " · ")
    }

    private static func rateText(_ bitsPerSecond: Int) -> String? {
        guard bitsPerSecond > 0 else { return nil }
        if bitsPerSecond >= 1_000_000 {
            return String(format: "%.1f Mbps", Double(bitsPerSecond) / 1_000_000)
        }
        return "\(bitsPerSecond / 1000) kbps"
    }

    private static func initialTitle(pageTitle: String?, url: URL) -> String {
        let trimmed = pageTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { return FileNamer.sanitize(trimmed) }
        let stem = url.deletingPathExtension().lastPathComponent
        let generic: Set<String> = ["", "/", "index", "master", "playlist", "manifest", "video", "chunklist"]
        if !generic.contains(stem.lowercased()) { return FileNamer.sanitize(stem) }
        return tr("فيديو", "Video")
    }
}

// MARK: - Pieces

/// A placeholder row with a light sweep while the playlist loads.
private struct ShimmerRow: View {
    @State private var phase: CGFloat = -0.6

    var body: some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(Color.primary.opacity(0.06))
            .frame(height: 68)
            .overlay {
                GeometryReader { geo in
                    LinearGradient(colors: [.clear, Color.white.opacity(0.22), .clear],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: geo.size.width * 0.45)
                        .offset(x: phase * geo.size.width)
                }
            }
            .clipShape(.rect(cornerRadius: 20, style: .continuous))
            .onAppear {
                withAnimation(.linear(duration: 1.25).repeatForever(autoreverses: false)) { phase = 1.2 }
            }
    }
}

/// Icon + title + message for the non-list states.
private struct StateMessage<Actions: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let message: String
    let actions: () -> Actions

    @State private var appeared = false

    init(symbol: String, tint: Color, title: String, message: String,
         @ViewBuilder actions: @escaping () -> Actions) {
        self.symbol = symbol
        self.tint = tint
        self.title = title
        self.message = message
        self.actions = actions
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 70, height: 70)
                .glassEffect(.regular.tint(tint.opacity(0.18)), in: .circle)
                .symbolEffect(.bounce, value: appeared)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            actions()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .transition(.scale(scale: 0.92).combined(with: .opacity))
        .onAppear { appeared = true }
    }
}
