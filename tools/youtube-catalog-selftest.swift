import Foundation

@main
struct YouTubeCatalogSelfTest {
    static func main() async {
        expect(offer(adaptive)?.title == "Zoo", "title")
        if case .manifest(let xml)? = offer(adaptive)?.source {
            expect(xml.contains("height=\"1080\""), "1080p video")
            expect(xml.contains("mp4a.40.2"), "aac audio")
            expect(xml.contains("lang=\"en\""), "audio language")
            expect(xml.contains(">English<"), "audio name")
            expect(xml.contains("PT19S"), "duration")
            expect(!xml.contains("vp9") && !xml.contains("itag=248"), "skip vp9")
            expect(!xml.contains("itag=251"), "skip opus")
            expect(xml.contains("height=\"360\"") && xml.contains("itag=18"), "progressive 360p fills a height adaptive video does not have")
            expect(xml.components(separatedBy: "height=\"360\"").count - 1 == 1, "one 360p row")
            expect(offer(adaptive)?.rank == 2, "1080p plus the extra 360p")
            expect(xml.contains("&amp;"), "query is escaped")
        } else {
            expect(false, "expected a synthesized manifest")
        }

        if case .hls(let url)? = offer(hls)?.source {
            expect(url.absoluteString.contains("hls_variant"), "master playlist wins over a single file")
            expect((offer(hls)?.rank ?? 0) > (offer(adaptive)?.rank ?? 0), "hls outranks a file list")
        } else {
            expect(false, "expected hls")
        }

        if case .dash(let url)? = offer(dash)?.source {
            expect(url.path.contains("/dash/"), "dash master")
        } else {
            expect(false, "expected dash")
        }

        expect(offer(sabr) == nil, "sabr is not a media file")
        expect(offer(cipher) == nil, "undeciphered signature is ignored")

        if case .manifest(let xml)? = offer(signed)?.source {
            expect(xml.contains("sig=abc"), "already-signed url is kept")
            expect(xml.contains("height=\"720\""), "720p")
        } else {
            expect(false, "expected signed manifest")
        }

        if case .manifest(let xml)? = offer(audioOnly)?.source {
            expect(xml.contains("contentType=\"audio\""), "audio-only offer")
            expect(!xml.contains("contentType=\"video\""), "no empty video set")
        } else {
            expect(false, "expected audio manifest")
        }

        if case .manifest(let xml)? = offer(ladder)?.source {
            for height in [1080, 720, 480, 360, 240, 144] {
                expect(xml.components(separatedBy: "height=\"\(height)\"").count - 1 == 1, "one \(height)p row")
            }
            expect(xml.contains("contentType=\"audio\"") && xml.contains("mp4a.40.2"), "aac paired with every quality")
            expect(!xml.contains("vp9") && !xml.contains("itag=18") && !xml.contains("itag=248"), "no vp9 and no second 360p")
            expect(offer(ladder)?.rank == 6, "six qualities")
        } else {
            expect(false, "expected the full ladder")
        }

        if case .manifest(let xml)? = offer(mweb360)?.source {
            expect(xml.contains("height=\"360\"") && xml.contains("itag=18"), "the only direct file is 360p")
            expect(!xml.contains("height=\"1080\""), "cipher and sabr 1080p are not playable files")
            expect(offer(mweb360)?.rank == 1, "thin catalog")
            expect((offer(hls)?.rank ?? 0) > (offer(mweb360)?.rank ?? 0), "an hls master replaces the 360p page response")
        } else {
            expect(false, "expected the mweb 360p manifest")
        }

        if case .manifest(let xml)? = offer(silentAdaptive)?.source {
            expect(xml.contains("height=\"360\"") && !xml.contains("height=\"1080\""), "video-only 1080p is not offered without audio")
        } else {
            expect(false, "expected the muxed fallback")
        }

        expect(YouTubePlayer.videoID(in: URL(string: "https://m.youtube.com/watch?v=aqz-KE-bpKQ")!) == "aqz-KE-bpKQ", "watch id")
        expect(YouTubePlayer.videoID(in: URL(string: "https://youtu.be/aqz-KE-bpKQ")!) == "aqz-KE-bpKQ", "short host")
        expect(YouTubePlayer.videoID(in: URL(string: "https://www.youtube.com/shorts/aqz-KE-bpKQ")!) == "aqz-KE-bpKQ", "shorts id")

        guard case .manifest(let ladderXML)? = offer(ladder)?.source else {
            expect(false, "ladder xml")
            return
        }
        let stored = CapturedManifestStore.shared.save(ladderXML)
        do {
            let info = try await DASHManifest.inspect(url: stored, headers: [:])
            let labels = info.variants.filter { !$0.isAudioOnly }.map(\.label)
            expect(labels == ["1080p 60", "720p", "480p", "360p", "240p", "144p"], "sheet lists every height, got \(labels)")
            expect(info.audioTracks.count == 1 && info.audioTracks[0].codecs?.contains("mp4a") == true, "one aac track for the mux")
            let video = try await DASHManifest.plan(url: stored, headers: [:], representationID: "299")
            let audio = try await DASHManifest.plan(url: stored, headers: [:], representationID: "140")
            expect(video.segments.count == 1 && video.segments[0].url.absoluteString.contains("itag=299"), "1080p file url")
            expect(audio.segments.count == 1 && audio.segments[0].url.absoluteString.contains("itag=140"), "aac file url")
        } catch {
            expect(false, "inspect failed: \(error)")
        }

        let episode1 = "abcdefghijk"
        let episode2 = "zyxwvutsrqp"
        var slot = YouTubeSession.slot(for: episode1, replacing: nil)
        slot = YouTubeSession.accept(videoID: episode1, pageID: episode1, rank: 10_000, slot: slot)!
        slot = YouTubeSession.slot(for: episode2, replacing: slot)
        expect(slot.videoID == episode2 && slot.rank == 0, "a new video drops the previous catalog even when it scored higher")
        expect(YouTubeSession.accept(videoID: episode1, pageID: episode2, rank: 10_000, slot: slot) == nil,
               "a late response for the previous video is ignored")
        let shown = YouTubeSession.accept(videoID: episode2, pageID: episode2, rank: 1, slot: slot)
        expect(shown?.rank == 1, "the new video's own catalog is shown")
        expect(YouTubeCatalog.parse(json: "{\"videoDetails\":{\"videoId\":\"\(episode2)\",\"title\":\"Episode 2\"},\"streamingData\":{\"hlsManifestUrl\":\"https://manifest.googlevideo.com/api/manifest/hls_variant/id/b\"}}")?.videoID == episode2,
               "catalog carries its video id")

        print("ok")
    }
}

private func offer(_ json: String) -> YouTubeOffer? {
    YouTubeCatalog.parse(json: json)
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL \(message)\n", stderr)
        exit(1)
    }
}

private let adaptive = """
{"videoDetails":{"title":"Zoo","lengthSeconds":"19"},"streamingData":{"adaptiveFormats":[
 {"itag":137,"mimeType":"video/mp4; codecs=\\"avc1.640028\\"","bitrate":4500000,"width":1920,"height":1080,"fps":30,"qualityLabel":"1080p","url":"https://rr.googlevideo.com/videoplayback?id=1&itag=137&mime=video%2Fmp4"},
 {"itag":248,"mimeType":"video/webm; codecs=\\"vp9\\"","bitrate":3000000,"height":1080,"url":"https://rr.googlevideo.com/videoplayback?id=1&itag=248"},
 {"itag":140,"mimeType":"audio/mp4; codecs=\\"mp4a.40.2\\"","bitrate":128000,"audioQuality":"AUDIO_QUALITY_MEDIUM","url":"https://rr.googlevideo.com/videoplayback?id=1&itag=140","audioTrack":{"displayName":"English","id":"en.4","audioIsDefault":true}},
 {"itag":251,"mimeType":"audio/webm; codecs=\\"opus\\"","bitrate":160000,"url":"https://rr.googlevideo.com/videoplayback?id=1&itag=251"}
],"formats":[
 {"itag":18,"mimeType":"video/mp4; codecs=\\"avc1.42001E, mp4a.40.2\\"","bitrate":500000,"height":360,"qualityLabel":"360p","url":"https://rr.googlevideo.com/videoplayback?id=1&itag=18"}
]}}
"""

private let hls = """
{"videoDetails":{"title":"Zoo"},"streamingData":{"hlsManifestUrl":"https://manifest.googlevideo.com/api/manifest/hls_variant/id/abc","adaptiveFormats":[{"itag":18,"mimeType":"video/mp4; codecs=\\"avc1.42001E, mp4a.40.2\\"","url":"https://rr.googlevideo.com/videoplayback?itag=18"}]}}
"""

private let dash = """
{"streamingData":{"dashManifestUrl":"https://manifest.googlevideo.com/api/manifest/dash/id/abc"}}
"""

private let sabr = """
{"streamingData":{"adaptiveFormats":[{"itag":137,"mimeType":"video/mp4; codecs=\\"avc1.640028\\"","height":1080,"url":"https://rr.googlevideo.com/videoplayback?sabr=1&itag=137"}]}}
"""

private let cipher = """
{"streamingData":{"adaptiveFormats":[{"itag":137,"mimeType":"video/mp4; codecs=\\"avc1.640028\\"","height":1080,"signatureCipher":"s=AAAA&sp=sig&url=https%3A%2F%2Frr.googlevideo.com%2Fvideoplayback%3Fitag%3D137"}]}}
"""

private let signed = """
{"streamingData":{"adaptiveFormats":[{"itag":137,"mimeType":"video/mp4; codecs=\\"avc1.640028\\"","height":720,"bitrate":2000000,"signatureCipher":"s=IGNORED&sp=sig&url=https%3A%2F%2Frr.googlevideo.com%2Fvideoplayback%3Fitag%3D137%26sig%3Dabc"}]}}
"""

private let ladder = """
{"videoDetails":{"title":"Ladder","lengthSeconds":"2335"},"streamingData":{"adaptiveFormats":[
 {"itag":137,"mimeType":"video/mp4; codecs=\\"avc1.640028\\"","bitrate":4500000,"width":1920,"height":1080,"fps":30,"url":"https://rr.googlevideo.com/videoplayback?itag=137"},
 {"itag":299,"mimeType":"video/mp4; codecs=\\"avc1.64002a\\"","bitrate":8000000,"width":1920,"height":1080,"fps":60,"url":"https://rr.googlevideo.com/videoplayback?itag=299"},
 {"itag":248,"mimeType":"video/webm; codecs=\\"vp9\\"","bitrate":3000000,"height":1080,"url":"https://rr.googlevideo.com/videoplayback?itag=248"},
 {"itag":136,"mimeType":"video/mp4; codecs=\\"avc1.4d401f\\"","bitrate":2500000,"width":1280,"height":720,"url":"https://rr.googlevideo.com/videoplayback?itag=136"},
 {"itag":135,"mimeType":"video/mp4; codecs=\\"avc1.4d401e\\"","bitrate":1200000,"width":854,"height":480,"url":"https://rr.googlevideo.com/videoplayback?itag=135"},
 {"itag":134,"mimeType":"video/mp4; codecs=\\"avc1.4d401e\\"","bitrate":700000,"width":640,"height":360,"url":"https://rr.googlevideo.com/videoplayback?itag=134"},
 {"itag":133,"mimeType":"video/mp4; codecs=\\"avc1.4d4015\\"","bitrate":400000,"width":426,"height":240,"url":"https://rr.googlevideo.com/videoplayback?itag=133"},
 {"itag":160,"mimeType":"video/mp4; codecs=\\"avc1.4d400c\\"","bitrate":200000,"width":256,"height":144,"url":"https://rr.googlevideo.com/videoplayback?itag=160"},
 {"itag":140,"mimeType":"audio/mp4; codecs=\\"mp4a.40.2\\"","bitrate":128000,"url":"https://rr.googlevideo.com/videoplayback?itag=140","audioTrack":{"displayName":"Arabic","id":"ar.4","audioIsDefault":true}},
 {"itag":251,"mimeType":"audio/webm; codecs=\\"opus\\"","bitrate":160000,"url":"https://rr.googlevideo.com/videoplayback?itag=251"}
],"formats":[
 {"itag":18,"mimeType":"video/mp4; codecs=\\"avc1.42001E, mp4a.40.2\\"","bitrate":302000,"height":360,"qualityLabel":"360p","url":"https://rr.googlevideo.com/videoplayback?itag=18"}
]}}
"""

private let mweb360 = """
{"videoDetails":{"title":"Episode","lengthSeconds":"2335"},"streamingData":{"adaptiveFormats":[
 {"itag":137,"mimeType":"video/mp4; codecs=\\"avc1.640028\\"","height":1080,"url":"https://rr.googlevideo.com/videoplayback?sabr=1&itag=137"},
 {"itag":136,"mimeType":"video/mp4; codecs=\\"avc1.4d401f\\"","height":720,"signatureCipher":"s=AAAA&sp=sig&url=https%3A%2F%2Frr.googlevideo.com%2Fvideoplayback%3Fitag%3D136"}
],"formats":[
 {"itag":18,"mimeType":"video/mp4; codecs=\\"avc1.42001E, mp4a.40.2\\"","bitrate":302000,"height":360,"qualityLabel":"360p","url":"https://rr.googlevideo.com/videoplayback?itag=18"}
]}}
"""

private let silentAdaptive = """
{"streamingData":{"adaptiveFormats":[
 {"itag":137,"mimeType":"video/mp4; codecs=\\"avc1.640028\\"","bitrate":4500000,"height":1080,"url":"https://rr.googlevideo.com/videoplayback?itag=137"}
],"formats":[
 {"itag":18,"mimeType":"video/mp4; codecs=\\"avc1.42001E, mp4a.40.2\\"","bitrate":302000,"height":360,"url":"https://rr.googlevideo.com/videoplayback?itag=18"}
]}}
"""

private let audioOnly = """
{"videoDetails":{"title":"Talk","lengthSeconds":"60"},"streamingData":{"adaptiveFormats":[
 {"itag":140,"mimeType":"audio/mp4; codecs=\\"mp4a.40.2\\"","bitrate":128000,"url":"https://rr.googlevideo.com/videoplayback?itag=140"}
]}}
"""
