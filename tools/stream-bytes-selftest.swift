import Foundation

@main
struct StreamBytesSelfTest {
    static func main() {
        var id3 = Data([0x49, 0x44, 0x33, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        var packet = Data(repeating: 0, count: 188)
        packet[0] = 0x47
        id3.append(packet)
        id3.append(packet)
        expect(StreamBytes.container(prefix: id3) == .ts, "ID3 then MPEG-TS is video, not raw AAC")

        var adts = Data([0x49, 0x44, 0x33, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        adts.append(contentsOf: [0xFF, 0xF1, 0x50, 0x80, 0x00, 0x1F, 0xFC])
        expect(StreamBytes.container(prefix: adts) == .packedAudio, "ID3 then ADTS stays packed audio")

        var ftyp = Data([0x00, 0x00, 0x00, 0x14])
        ftyp.append(Data("ftypisom".utf8))
        ftyp.append(Data(count: 4))
        expect(StreamBytes.container(prefix: ftyp) == .fmp4, "ftyp is fragmented or progressive mp4")
        expect(StreamBytes.container(prefix: Data("<html><body>denied</body></html>".utf8)) == nil, "an error page is not media")
        expect(StreamBytes.problem(in: Data()) == "empty file", "empty download")

        let whole = Data("0123456789".utf8)
        expect(StreamBytes.rangedBody(whole, status: 200, rangeHeader: "bytes=2-5", contentRange: nil) == Data("2345".utf8),
               "a 200 that ignored Range is sliced before the pieces are joined")
        expect(StreamBytes.rangedBody(Data("2345".utf8), status: 206, rangeHeader: "bytes=2-5", contentRange: "bytes 2-5/10") == Data("2345".utf8),
               "206 is already the slice")

        let playlist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-TARGETDURATION:6
        #EXT-X-MAP:URI="init.mp4"
        #EXTINF:6.0,
        seg0.m4s
        #EXTINF:6.0,
        seg1.m4s
        #EXT-X-ENDLIST
        """
        let track = try! HLSPlanner.parse(playlist, baseURL: URL(string: "https://example.com/playlist.m3u8")!, role: .video)
        expect(track.container == .fmp4, "EXT-X-MAP means fMP4")
        expect(track.initSegment?.url.absoluteString == "https://example.com/init.mp4", "init segment is kept")
        expect(track.segments.count == 2, "both media segments")

        guard let flat = StreamBytes.flatten(fragmentedFixture()) else {
            expect(false, "fragmented mp4 should become progressive")
            return
        }
        expect(sampleCount(flat) == 2, "both fragment samples survived, got \(sampleCount(flat))")
        expect(flat.range(of: Data("aaaabbbb".utf8)) != nil, "sample bytes are in the mdat")
        expect(flat.range(of: Data("avc1".utf8)) != nil, "video sample entry is kept")

        var junk = Data(count: 12_000)
        junk[0] = 0xFF
        junk[1] = 0xF1
        junk[2] = 0x4C
        junk[3] = 0x83
        junk[4] = 0xFF
        junk[5] = 0xE0 // claims a frame longer than the buffer while plenty of bytes remain
        let real = adtsFrame(payload: Data([0x11, 0x22]))
        junk.append(real)
        junk.append(real)
        let scanned = StreamBytes.scanADTS(junk)
        expect(scanned.frames.count == 2, "a false sync does not drop the rest of a long audio track, got \(scanned.frames.count)")

        let ticks = Int64(1024 * 90_000 / 44100)
        let frameCount = 45 * 60 * 44100 / 1024
        var lastPTS: Int64?
        for index in 0..<frameCount {
            let proposed = Int64(index) * ticks
            guard let pts = StreamBytes.audioPTS(proposed: proposed, lastQueued: lastPTS) else {
                expect(false, "dropped audio frame \(index) of a 45 minute track")
                return
            }
            lastPTS = pts
        }
        expect(lastPTS == Int64(frameCount - 1) * ticks, "45 minutes of AAC timestamps stay continuous")
        let rewind = (lastPTS ?? 0) - 10 * 60 * 90_000
        expect(StreamBytes.audioPTS(proposed: rewind, lastQueued: lastPTS) == (lastPTS ?? 0) + 1,
               "a 10 minute timestamp rewind does not discard the remaining audio")

        print("ok")
    }
}

private func adtsFrame(payload: Data) -> Data {
    let length = 7 + payload.count
    var header = Data(count: 7)
    header[0] = 0xFF
    header[1] = 0xF1
    header[2] = 0x4C // 48 kHz, stereo
    header[3] = 0x80 | UInt8((length >> 11) & 0x3)
    header[4] = UInt8((length >> 3) & 0xFF)
    header[5] = UInt8((length & 0x7) << 5)
    return header + payload
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL \(message)\n", stderr)
        exit(1)
    }
}

/// One video track, two 4-byte samples in a single moof, sample table still empty (the YouTube fMP4 shape).
private func fragmentedFixture() -> Data {
    let stsd = box("stsd", be32(0) + be32(1) + box("avc1", Data(count: 78)))
    let stsz = box("stsz", be32(0) + be32(0) + be32(0))
    let stbl = box("stbl", stsd + stsz)
    let dinf = box("dinf", box("dref", be32(0) + be32(1) + box("url ", be32(1))))
    let vmhd = box("vmhd", be32(1) + Data(count: 8))
    let minf = box("minf", vmhd + dinf + stbl)
    var mdhd = Data([0, 0, 0, 0])
    mdhd.append(be32(0) + be32(0) + be32(1000) + be32(0) + be16(0x55C4) + be16(0))
    let hdlr = box("hdlr", be32(0) + be32(0) + Data("vide".utf8) + Data(count: 12) + Data([0]))
    let mdia = box("mdia", box("mdhd", mdhd) + hdlr + minf)
    var tkhd = Data([0, 0, 0, 3])
    tkhd.append(be32(0) + be32(0) + be32(1) + be32(0) + be32(0))
    tkhd.append(Data(count: 8 + 8 + 36))
    tkhd.append(be32(0) + be32(0))
    let trak = box("trak", box("tkhd", tkhd) + mdia)
    let moov = box("moov", box("mvhd", Data(count: 100)) + trak)

    // tfhd: default-base-is-moof, default duration, default size. Track 1.
    let tfhdFlags: UInt32 = 0x020000 | 0x000008 | 0x000010
    let tfhd = box("tfhd", be32(tfhdFlags) + be32(1) + be32(1000) + be32(4))
    let trunFlags: UInt32 = 0x000001 | 0x000200
    // data_offset and two sample sizes are filled after the moof size is known.
    let trunPayload = be32(trunFlags) + be32(2) + be32(0) + be32(4) + be32(4)
    let trun = box("trun", trunPayload)
    let traf = box("traf", tfhd + trun)
    let mfhd = box("mfhd", be32(0) + be32(1))
    var moof = box("moof", mfhd + traf)
    let dataOffset = UInt32(moof.count + 8)
    // data_offset sits after version/flags (4) + sample_count (4) inside the trun payload,
    // and the trun box starts after mfhd inside the moof payload.
    let trunBoxStart = 8 + mfhd.count + 8 + tfhd.count
    let dataOffsetAt = trunBoxStart + 8 + 8
    moof.replaceSubrange(dataOffsetAt..<(dataOffsetAt + 4), with: be32(dataOffset))
    let mdat = box("mdat", Data("aaaabbbb".utf8))
    let ftyp = box("ftyp", Data("isom".utf8) + be32(0) + Data("isom".utf8))
    return ftyp + moov + moof + mdat
}

private func sampleCount(_ file: Data) -> Int {
    var offset = 0
    while offset + 16 <= file.count {
        let size = Int(beRead(file, offset))
        let type = String(bytes: file.dropFirst(offset + 4).prefix(4), encoding: .ascii) ?? ""
        guard size >= 8, offset + size <= file.count else { return -1 }
        if type == "stsz" { return Int(beRead(file, offset + 16)) }
        if ["moov", "trak", "mdia", "minf", "stbl"].contains(type) {
            offset += 8
            continue
        }
        offset += size
    }
    return -1
}

private func beRead(_ data: Data, _ offset: Int) -> UInt32 {
    data.dropFirst(offset).prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
}

private func be32(_ value: UInt32) -> Data {
    var big = value.bigEndian
    return Data(bytes: &big, count: 4)
}

private func be16(_ value: UInt16) -> Data {
    var big = value.bigEndian
    return Data(bytes: &big, count: 2)
}

private func box(_ type: String, _ payload: Data) -> Data {
    be32(UInt32(8 + payload.count)) + Data(type.utf8) + payload
}
