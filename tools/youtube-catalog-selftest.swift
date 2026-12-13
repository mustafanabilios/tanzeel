import Foundation

@main
struct YouTubeCatalogSelfTest {
    static func main() {
        expect(offer(adaptive)?.title == "Zoo", "title")
        if case .manifest(let xml)? = offer(adaptive)?.source {
            expect(xml.contains("height=\"1080\""), "1080p video")
            expect(xml.contains("mp4a.40.2"), "aac audio")
            expect(xml.contains("lang=\"en\""), "audio language")
            expect(xml.contains(">English<"), "audio name")
            expect(xml.contains("PT19S"), "duration")
            expect(!xml.contains("vp9") && !xml.contains("itag=248"), "skip vp9")
            expect(!xml.contains("itag=251"), "skip opus")
            expect(!xml.contains("itag=18"), "muxed file is not a second quality when adaptive video exists")
            expect(xml.contains("&amp;"), "query is escaped")
        } else {
            expect(false, "expected a synthesized manifest")
        }

        if case .hls(let url)? = offer(hls)?.source {
            expect(url.absoluteString.contains("hls_variant"), "master playlist wins over a single file")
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

private let audioOnly = """
{"videoDetails":{"title":"Talk","lengthSeconds":"60"},"streamingData":{"adaptiveFormats":[
 {"itag":140,"mimeType":"audio/mp4; codecs=\\"mp4a.40.2\\"","bitrate":128000,"url":"https://rr.googlevideo.com/videoplayback?itag=140"}
]}}
"""
