import Merula
import SwiftUI

/// Merula's look inside Tanzeel: ink, ivory and the amber of the beak.
enum MerulaStyle {
    static let ink = Color(red: 0.07, green: 0.075, blue: 0.09)
    static let night = Color(red: 0.17, green: 0.16, blue: 0.20)
    static let ivory = Color(red: 0.97, green: 0.945, blue: 0.90)
    static let beak = Color(red: 1.0, green: 0.70, blue: 0.0)
    static let gradient = LinearGradient(colors: [night, ink], startPoint: .topLeading, endPoint: .bottomTrailing)

    static var title: String { tr("شغّل كل إشي مع Merula", "Play anything with Merula") }
    static var subtitle: String {
        tr("MKV وMP4 وAVI وباقي الصيغ، والترجمة بتيجي لحالها، وبتكمل من وين وقفت",
           "MKV, MP4, AVI and more. Subtitles come by themselves, and you go on where you stopped")
    }
}

/// The play button that is also a beak, on ink.
struct MerulaBadge: View {
    var size: CGFloat = 52

    var body: some View {
        Image(systemName: "play.fill")
            .font(.system(size: size * 0.42, weight: .black))
            .foregroundStyle(MerulaStyle.beak)
            .offset(x: size * 0.03)
            .frame(width: size, height: size)
            .background(MerulaStyle.ivory, in: Circle())
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityHidden(true)
    }
}

/// The card in My Files: the film someone stopped in, or what Merula is.
struct MerulaHeroCard: View {
    private var pro: ProStore { ProStore.shared }
    private var host: MerulaHost { MerulaHost.shared }
    @State private var last: Merula.Unfinished?
    @State private var picture: UIImage?

    var body: some View {
        Group {
            if let last { resume(last) } else { introduction }
        }
        .task(id: host.version) {
            last = Merula.shared.unfinished(limit: 1).first
            var found: UIImage?
            if let last { found = await Merula.shared.picture(of: last.id) }
            picture = found
        }
    }

    private var introduction: some View {
        Button { host.openLibrary() } label: {
            HStack(spacing: 14) {
                MerulaBadge(size: 54)
                VStack(alignment: .leading, spacing: 4) {
                    if MerulaHost.isNew || !pro.isPro {
                        HStack(spacing: 6) {
                            if MerulaHost.isNew { NewBadge(onColor: true) }
                            if !pro.isPro { ProBadge() }
                        }
                    }
                    Text(MerulaStyle.title).font(.headline).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.8)
                    Text(MerulaStyle.subtitle).font(.footnote).foregroundStyle(.white.opacity(0.82)).lineLimit(3)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.footnote.weight(.bold)).foregroundStyle(.white.opacity(0.7))
            }
            .modifier(CardSurface())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("merula.card")
    }

    /// Two buttons side by side: go on with the film, or see everything.
    private func resume(_ film: Merula.Unfinished) -> some View {
        HStack(spacing: 14) {
            Button { if let url = film.url { host.open(url) } } label: {
                HStack(spacing: 14) {
                    ZStack {
                        if let picture { Image(uiImage: picture).resizable().scaledToFill() } else { Color.white.opacity(0.08) }
                        Image(systemName: "play.fill").font(.title3).foregroundStyle(.white).shadow(radius: 6).environment(\.layoutDirection, .leftToRight)
                    }
                    .frame(width: 104, height: 60)
                    .clipShape(.rect(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(tr("كمّل المشاهدة", "Continue watching")).font(.caption.weight(.semibold)).foregroundStyle(MerulaStyle.beak)
                        Text(film.title).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1).truncationMode(.middle)
                        ProgressView(value: min(1, max(0, film.progress))).tint(MerulaStyle.beak)
                        Text(film.remaining).font(.caption2).foregroundStyle(.white.opacity(0.7))
                    }
                }
                .contentShape(Rectangle())
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            Button { host.openLibrary() } label: {
                Image(systemName: "square.grid.2x2.fill").font(.footnote).foregroundStyle(.white.opacity(0.85))
                    .frame(width: 40, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(tr("مكتبة Merula", "Merula's library"))
        }
        .buttonStyle(.plain)
        .modifier(CardSurface())
    }

    private struct CardSurface: ViewModifier {
        func body(content: Content) -> some View {
            content
                .padding(14)
                .background(MerulaStyle.gradient, in: .rect(cornerRadius: 24))
                .overlay { RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1) }
                .contentShape(.rect(cornerRadius: 24))
        }
    }
}

/// Settings: what Merula is, and whether it opens every video and song.
struct MerulaSettingsSection: View {
    let openLibrary: () -> Void
    let onUpgrade: () -> Void
    @AppStorage(MerulaHost.opensMediaKey) private var opensMedia = true
    private var pro: ProStore { ProStore.shared }

    var body: some View {
        Section {
            Button(action: openLibrary) {
                HStack(spacing: 12) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 16, weight: .black))
                        .foregroundStyle(MerulaStyle.beak)
                        .environment(\.layoutDirection, .leftToRight)
                        .frame(width: 36, height: 36)
                        .background(MerulaStyle.gradient, in: .rect(cornerRadius: 10))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        if MerulaHost.isNew || !pro.isPro {
                            HStack(spacing: 6) {
                                if MerulaHost.isNew { NewBadge() }
                                if !pro.isPro { ProBadge() }
                            }
                        }
                        Text(MerulaStyle.title).font(.body.weight(.semibold)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                        Text(tr("مشغّل الفيديو والصوت", "The video and music player")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .padding(.vertical, 4)
            }
            Toggle(isOn: Binding(get: { opensMedia && pro.isPro }, set: { on in if pro.isPro { opensMedia = on } else { onUpgrade() } })) {
                HStack(spacing: 6) {
                    Label(tr("افتح الميديا بـ Merula", "Open media with Merula"), systemImage: "play.rectangle")
                    if !pro.isPro { ProBadge() }
                }
            }
        } footer: {
            Text(pro.isPro
                 ? tr("كل فيديو وصوت بتضغط عليه بيفتح بـ Merula. لو طفّيته بترجع معاينة آبل، وبتضل تقدر تختار Merula بالضغط المطوّل.",
                      "Every video and song you tap opens in Merula. Turned off, Apple's preview comes back, and a long press still offers Merula.")
                 : tr("بدون Pro بتقدر تجرّب Merula 3 دقايق مع كل ملف: اضغط مطوّلاً على فيديو أو صوت.",
                      "Without Pro you can try Merula for 3 minutes with every file: press and hold a video or a song."))
        }
    }
}

/// "Open with Merula", in the long-press menus.
struct MerulaMenuButton: View {
    let url: URL
    var among: [URL] = []

    var body: some View {
        if MerulaHost.offers(url) {
            Button { MerulaHost.shared.open(url, among: among) } label: {
                Label(ProStore.shared.isPro ? tr("افتح بـ Merula", "Open with Merula") : tr("جرّبه بـ Merula", "Try it with Merula"), systemImage: "play.rectangle")
            }
        }
    }
}

// MARK: - What plays on

/// Above the tabs while a song or a film in its own window plays on.
struct MerulaBar: View {
    private var merula: Merula { Merula.shared }
    @State private var picture: UIImage?

    var body: some View {
        if let now = merula.nowPlaying {
            HStack(spacing: 10) {
                Button { MerulaHost.shared.showNowPlaying() } label: {
                    HStack(spacing: 10) {
                        Group {
                            if let picture { Image(uiImage: picture).resizable().scaledToFill() } else {
                                Image(systemName: now.isAudio ? "music.note" : "film").foregroundStyle(MerulaStyle.beak).frame(maxWidth: .infinity, maxHeight: .infinity).background(MerulaStyle.ink)
                            }
                        }
                        .frame(width: 32, height: 32).clipShape(.rect(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 0) {
                            Text(now.title).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                            if let caption = now.caption { Text(caption).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(tr("يعمل الآن: \(now.title)", "Now playing: \(now.title)"))
                Button { merula.togglePlayPause() } label: {
                    Image(systemName: now.isPlaying ? "pause.fill" : "play.fill").font(.body).contentTransition(.symbolEffect(.replace)).frame(width: 40, height: 40).contentShape(Rectangle())
                }
                .accessibilityLabel(now.isPlaying ? tr("إيقاف مؤقت", "Pause") : tr("تشغيل", "Play"))
                Button { merula.stop() } label: { Image(systemName: "xmark").font(.footnote.weight(.bold)).frame(width: 34, height: 40).contentShape(Rectangle()) }
                    .accessibilityLabel(tr("إغلاق", "Close"))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .task(id: now.id) { picture = await merula.picture(of: now.id) }
        }
    }
}

extension View {
    /// The system's own place above the tab bar where it has one, a floating bar before that.
    @ViewBuilder
    func merulaBar() -> some View {
        let shows = Merula.shared.nowPlaying != nil && !MerulaHost.shared.isOpen
        if #available(iOS 26.1, *) {
            tabViewBottomAccessory(isEnabled: shows) { MerulaBar() }
        } else {
            overlay(alignment: .bottom) { if shows { MerulaBar().frame(height: 48).glassEffect(.regular, in: .capsule).padding(.horizontal, 20).padding(.bottom, 62) } }
        }
    }

    /// On the iPad, at the bottom of the workspace.
    func merulaPadBar() -> some View {
        overlay(alignment: .bottom) {
            if Merula.shared.nowPlaying != nil, !MerulaHost.shared.isOpen {
                MerulaBar().frame(maxWidth: 460).frame(height: 52).glassEffect(.regular, in: .capsule).padding(.bottom, 18)
            }
        }
    }
}

// MARK: - The first time

/// One page: what Merula does, and what is free. Still pictures only.
struct MerulaTourView: View {
    let onFinish: () -> Void
    let onLater: () -> Void
    private var pro: ProStore { ProStore.shared }

    var body: some View {
        ZStack {
            LinearGradient(colors: [MerulaStyle.night, MerulaStyle.ink, .black], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Button(action: onLater) { Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).frame(width: 26, height: 26) }
                        .buttonStyle(.glass).buttonBorderShape(.circle).accessibilityLabel(tr("إغلاق", "Close"))
                }
                .padding(.horizontal, 20)
                ScrollView {
                    VStack(spacing: 24) {
                        MerulaBadge(size: 116).padding(.top, 20)
                        VStack(spacing: 10) {
                            Text(tr("Merula صارت داخل Tanzeel", "Merula is inside Tanzeel")).font(.system(size: 30, weight: .heavy)).minimumScaleFactor(0.7)
                            Text(tr("مشغّل فيديو وصوت لكل ملفاتك، بدون ما تنقلها لأي مكان.", "A video and music player for all your files, without moving them anywhere."))
                                .font(.callout).foregroundStyle(.white.opacity(0.82))
                        }
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        VStack(alignment: .leading, spacing: 16) {
                            row("film.stack.fill", tr("كل الصيغ: MKV وAVI وWebM وغيرها، بدون تحويل", "Every format: MKV, AVI, WebM and more, nothing to convert"))
                            row("captions.bubble.fill", tr("الترجمة من الملف نفسه، أو من جنبه، أو من مواقع الترجمة", "Subtitles from the file, from next to it, or from subtitle sites"))
                            row("arrow.counterclockwise", tr("بتكمل من نفس الثانية اللي وقفت عندها", "You go on at the very second you stopped"))
                            row("headphones", tr("الصوت بيضل شغّال والشاشة مقفولة", "Sound goes on with the screen locked"))
                            if !pro.isPro { row("hourglass", tr("جرّبها 3 دقايق مع أي ملف، وبعدها مع Tanzeel Pro", "Try it for 3 minutes with any file. After that it's part of Tanzeel Pro")) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                        .background(.white.opacity(0.08), in: .rect(cornerRadius: 24))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 24)
                }
                .scrollBounceBehavior(.basedOnSize)
                Button(action: onFinish) {
                    Text(tr("ابدأ", "Start")).font(.headline).foregroundStyle(MerulaStyle.ink).frame(maxWidth: .infinity).padding(.vertical, 17).background(MerulaStyle.beak, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
                .accessibilityIdentifier("merula.start")
            }
            .frame(maxWidth: 640)
        }
        .environment(\.colorScheme, .dark)
    }

    private func row(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(MerulaStyle.beak).frame(width: 30).accessibilityHidden(true)
            Text(text).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
        }
    }
}
