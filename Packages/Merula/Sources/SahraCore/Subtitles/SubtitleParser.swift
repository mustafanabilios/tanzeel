import Foundation

public enum SubtitleFormat: String, Sendable, Codable {
    case srt, vtt, ass, ttml, microDVD
}

public enum SubtitleParserError: Error, Equatable { case unreadableText, unknownFormat, empty }

public struct ParsedSubtitle: Sendable {
    public let format: SubtitleFormat
    public let captions: [Caption]
}

/// Reads text subtitle files. The format comes from the content, since names are often wrong.
public enum SubtitleParser {
    public static func parse(_ data: Data, language: String? = nil, framesPerSecond: Double? = nil) throws -> ParsedSubtitle {
        guard let raw = SubtitleText.decode(data, language: language) else { throw SubtitleParserError.unreadableText }
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\0", with: "")
        guard let format = detect(text) else { throw SubtitleParserError.unknownFormat }
        let captions: [Caption]
        switch format {
        case .srt: captions = SRTParser.parse(text)
        case .vtt: captions = VTTParser.parse(text)
        case .ass: captions = ASSParser.parse(text)
        case .ttml: captions = TTMLParser.parse(text)
        case .microDVD: captions = MicroDVDParser.parse(text, framesPerSecond: framesPerSecond ?? 23.976)
        }
        let usable = captions.filter { $0.end > $0.start && $0.text.contains { !$0.isWhitespace } }
        guard !usable.isEmpty else { throw SubtitleParserError.empty }
        return ParsedSubtitle(format: format, captions: usable.enumerated().map { index, caption in
            var numbered = caption
            numbered.id = index
            return numbered
        })
    }

    static func detect(_ text: String) -> SubtitleFormat? {
        let head = String(text.prefix(8000)).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        if head.hasPrefix("WEBVTT") { return .vtt }
        if head.hasPrefix("[Script Info]") || head.contains("\n[Events]") || head.contains("[V4+ Styles]") || head.contains("[V4 Styles]") { return .ass }
        if head.hasPrefix("<"), head.contains("<tt") || head.contains(":tt ") { return .ttml }
        if head.range(of: #"^\{\d+\}\{\d+\}"#, options: .regularExpression) != nil { return .microDVD }
        if head.range(of: #"\d{1,3}:\d{1,2}:\d{1,2}[,.:]\d{1,3}\s*-+>\s*\d{1,3}:"#, options: .regularExpression) != nil { return .srt }
        return nil
    }

    /// "01:02:03,450", "02:03.450" and close misspellings.
    static func seconds(_ stamp: Substring) -> Double? {
        let parts = stamp.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard (2...4).contains(parts.count) else { return nil }
        var values = parts.map(String.init)
        if values.count == 4 { values = Array(values[0...1]) + ["\(values[2]).\(values[3])"] }
        guard let last = Double(values.removeLast()) else { return nil }
        var total = last
        var unit = 60.0
        for value in values.reversed() {
            guard let number = Double(value) else { return nil }
            total += number * unit
            unit *= 60
        }
        return total
    }
}

// MARK: - Inline tags shared by SRT and WebVTT

enum InlineMarkup {
    /// Handles `<i>`, `<b>`, `<u>`, `<s>`, `<font color>`, WebVTT `<v>` and `<c>`, entities, and `{\an8}` left in SRT files.
    static func parse(_ text: String) -> (runs: [CaptionRun], placement: CaptionPlacement?) {
        var placement: CaptionPlacement?
        var source = text
        while let range = source.range(of: #"\{\\[^}]*\}"#, options: .regularExpression) {
            let tag = source[range]
            if let an = tag.range(of: #"\\an?[1-9]"#, options: .regularExpression), let digit = tag[an].last?.wholeNumberValue {
                placement = CaptionPlacement(alignment: digit)
            }
            source.removeSubrange(range)
        }

        var runs: [CaptionRun] = []
        var bold = 0, italic = 0, underline = 0, strike = 0
        var colors: [CaptionColor?] = []
        var buffer = ""

        func flush() {
            guard !buffer.isEmpty else { return }
            runs.append(CaptionRun(unescape(buffer), bold: bold > 0, italic: italic > 0, underline: underline > 0,
                                   strikethrough: strike > 0, color: colors.last ?? nil))
            buffer = ""
        }

        var index = source.startIndex
        while index < source.endIndex {
            let character = source[index]
            guard character == "<", let close = source[index...].firstIndex(of: ">") else {
                buffer.append(character)
                index = source.index(after: index)
                continue
            }
            let inside = source[source.index(after: index)..<close]
            let isClosing = inside.hasPrefix("/")
            let name = inside.drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber }.lowercased()
            let isTag = isClosing || inside.first.map { $0.isLetter || $0.isNumber } == true
            guard isTag else {
                buffer.append(character)
                index = source.index(after: index)
                continue
            }
            flush()
            let step = isClosing ? -1 : 1
            switch name {
            case "b", "strong": bold = max(0, bold + step)
            case "i", "em": italic = max(0, italic + step)
            case "u": underline = max(0, underline + step)
            case "s", "strike": strike = max(0, strike + step)
            case "font":
                if isClosing { _ = colors.popLast() } else { colors.append(color(in: String(inside)) ?? (colors.last ?? nil)) }
            case "br": buffer.append("\n")
            default: break
            }
            index = source.index(after: close)
        }
        flush()
        return (trimmed(runs), placement)
    }

    static func trimmed(_ runs: [CaptionRun]) -> [CaptionRun] {
        var out = runs
        while let first = out.first {
            let text = String(first.text.drop { $0.isWhitespace })
            if text.isEmpty { out.removeFirst() } else { out[0].text = text; break }
        }
        while let last = out.last {
            var text = last.text
            while text.last?.isWhitespace == true { text.removeLast() }
            if text.isEmpty { out.removeLast() } else { out[out.count - 1].text = text; break }
        }
        return out
    }

    static func unescape(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var t = text
        for (entity, value) in [("&nbsp;", "\u{A0}"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"),
                                ("&apos;", "'"), ("&lrm;", "\u{200E}"), ("&rlm;", "\u{200F}"), ("&amp;", "&")] {
            t = t.replacingOccurrences(of: entity, with: value)
        }
        return t
    }

    static func color(in tag: String) -> CaptionColor? {
        guard let range = tag.range(of: #"(?i)color\s*=\s*["']?#?[0-9a-z]+"#, options: .regularExpression) else { return nil }
        let value = tag[range].split(separator: "=").last.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'#")) } ?? ""
        return named[value.lowercased()] ?? hex(value)
    }

    static func hex(_ value: String) -> CaptionColor? {
        let digits = value.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard digits.count == 6 || digits.count == 8, let number = UInt32(digits.prefix(6), radix: 16) else { return nil }
        return CaptionColor(red: UInt8(number >> 16 & 0xFF), green: UInt8(number >> 8 & 0xFF), blue: UInt8(number & 0xFF))
    }

    static let named: [String: CaptionColor] = [
        "white": .init(red: 255, green: 255, blue: 255), "yellow": .init(red: 255, green: 255, blue: 0),
        "red": .init(red: 255, green: 0, blue: 0), "green": .init(red: 0, green: 128, blue: 0),
        "lime": .init(red: 0, green: 255, blue: 0), "blue": .init(red: 0, green: 0, blue: 255),
        "cyan": .init(red: 0, green: 255, blue: 255), "magenta": .init(red: 255, green: 0, blue: 255),
        "orange": .init(red: 255, green: 165, blue: 0), "gray": .init(red: 128, green: 128, blue: 128),
    ]
}

// MARK: - SubRip

enum SRTParser {
    static func parse(_ text: String) -> [Caption] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var captions: [Caption] = []
        var index = 0
        while index < lines.count {
            guard let (start, end) = timing(lines[index]) else {
                index += 1
                continue
            }
            index += 1
            var body: [Substring] = []
            while index < lines.count, timing(lines[index]) == nil {
                body.append(lines[index])
                index += 1
            }
            // The counter of the next caption was collected with this one.
            if index < lines.count {
                while body.last?.allSatisfy(\.isWhitespace) == true { body.removeLast() }
                if body.count > 1 || body.first?.allSatisfy(\.isNumber) == true,
                   let last = body.last, last.trimmingCharacters(in: .whitespaces).allSatisfy(\.isNumber),
                   body.count == 1 || body[body.count - 2].allSatisfy(\.isWhitespace) {
                    body.removeLast()
                }
            }
            let joined = body.map(String.init).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            let (runs, placement) = InlineMarkup.parse(joined)
            captions.append(Caption(id: captions.count, start: start, end: end, runs: runs, placement: placement))
        }
        return captions
    }

    static func timing(_ line: Substring) -> (Double, Double)? {
        guard let arrow = line.range(of: #"\s*-+>\s*"#, options: .regularExpression),
              let start = SubtitleParser.seconds(line[..<arrow.lowerBound]),
              let end = SubtitleParser.seconds(line[arrow.upperBound...].prefix { !$0.isWhitespace }) else { return nil }
        return (start, end)
    }
}

// MARK: - WebVTT

enum VTTParser {
    static func parse(_ text: String) -> [Caption] {
        var captions: [Caption] = []
        for block in text.components(separatedBy: "\n\n") {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: true)
            guard let head = lines.firstIndex(where: { SRTParser.timing($0) != nil }),
                  let (start, end) = SRTParser.timing(lines[head]) else { continue }
            let (runs, inline) = InlineMarkup.parse(lines[(head + 1)...].joined(separator: "\n"))
            captions.append(Caption(id: captions.count, start: start, end: end, runs: runs,
                                    placement: inline ?? placement(lines[head])))
        }
        return captions
    }

    /// `line:` and `align:` settings after the timing.
    static func placement(_ line: Substring) -> CaptionPlacement? {
        var vertical: Double?, column = 2
        for setting in line.split(separator: " ") {
            let pair = setting.split(separator: ":", maxSplits: 1)
            guard pair.count == 2 else { continue }
            let value = pair[1].split(separator: ",").first.map(String.init) ?? ""
            switch pair[0] {
            case "line":
                if value.hasSuffix("%") { vertical = Double(value.dropLast()).map { $0 / 100 } }
                else if let row = Int(value) { vertical = row < 0 ? nil : min(Double(row) / 15, 1) }
            case "align": column = ["start": 1, "left": 1, "end": 3, "right": 3][value] ?? 2
            default: break
            }
        }
        guard vertical != nil || column != 2 else { return nil }
        let row = (vertical ?? 1) < 0.34 ? 6 : (vertical ?? 1) < 0.67 ? 3 : 0
        return CaptionPlacement(alignment: row + column)
    }
}

// MARK: - Advanced SubStation Alpha

enum ASSParser {
    struct Style {
        var size = 20.0
        var bold = false, italic = false, underline = false, strike = false
        var color: CaptionColor?
        var alignment = 2
    }

    static func parse(_ text: String) -> [Caption] {
        var section = ""
        var width = 384.0, height = 288.0
        var styles: [String: Style] = [:]
        var styleFormat: [String] = [], eventFormat = ["layer", "start", "end", "style", "name", "marginl", "marginr", "marginv", "effect", "text"]
        var legacy = false
        var events: [(start: Double, end: Double, style: String, text: String)] = []

        for rawLine in text.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                section = line.lowercased()
                if section.hasPrefix("[v4 ") { legacy = true }
                continue
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch (section, key) {
            case ("[script info]", "playresx"): width = Double(value) ?? width
            case ("[script info]", "playresy"): height = Double(value) ?? height
            case (_, "format") where section.contains("styles"): styleFormat = fields(value)
            case (_, "format") where section == "[events]": eventFormat = fields(value)
            case (_, "style") where section.contains("styles"):
                let parts = value.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                let row = Dictionary(zip(styleFormat, parts), uniquingKeysWith: { a, _ in a })
                var style = Style()
                style.size = row["fontsize"].flatMap(Double.init) ?? 20
                style.bold = isOn(row["bold"])
                style.italic = isOn(row["italic"])
                style.underline = isOn(row["underline"])
                style.strike = isOn(row["strikeout"])
                style.color = row["primarycolour"].flatMap(color)
                let alignment = row["alignment"].flatMap(Int.init) ?? 2
                style.alignment = legacy ? legacyAlignment(alignment) : alignment
                if let name = row["name"] { styles[name.trimmingCharacters(in: CharacterSet(charactersIn: "*"))] = style }
            case ("[events]", "dialogue"):
                let parts = value.split(separator: ",", maxSplits: max(0, eventFormat.count - 1), omittingEmptySubsequences: false).map(String.init)
                let row = Dictionary(zip(eventFormat, parts), uniquingKeysWith: { a, _ in a })
                guard let start = row["start"].flatMap({ SubtitleParser.seconds(Substring($0)) }),
                      let end = row["end"].flatMap({ SubtitleParser.seconds(Substring($0)) }), let body = row["text"] else { continue }
                let name = (row["style"] ?? "Default").trimmingCharacters(in: CharacterSet(charactersIn: " *"))
                events.append((start, end, name, body))
            default: break
            }
        }

        // Dialogue sets the normal size. Signs and titles are measured against it.
        let usage = Dictionary(grouping: events, by: \.style).mapValues(\.count)
        let mainStyle = usage.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? "Default"
        let base = styles[mainStyle]?.size ?? 20

        return events.enumerated().compactMap { index, event in
            let style = styles[event.style] ?? styles["Default"] ?? Style()
            let (runs, placement) = render(event.text, style: style, styles: styles, base: base, width: width, height: height)
            guard !runs.isEmpty else { return nil }
            return Caption(id: index, start: event.start, end: event.end, runs: runs, placement: placement.isDefault ? nil : placement)
        }
    }

    static func render(_ text: String, style initial: Style, styles: [String: Style], base: Double,
                       width: Double, height: Double) -> ([CaptionRun], CaptionPlacement) {
        var style = initial
        var placement = CaptionPlacement(alignment: initial.alignment)
        var runs: [CaptionRun] = []
        var drawing = false
        var buffer = ""

        func flush() {
            defer { buffer = "" }
            guard !buffer.isEmpty, !drawing else { return }
            let plain = buffer.replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: " ")
                .replacingOccurrences(of: "\\h", with: "\u{A0}")
            let scale = base > 0 ? min(max(style.size / base, 0.6), 2) : 1
            let isWhite = style.color.map { $0.red > 235 && $0.green > 235 && $0.blue > 235 } ?? true
            runs.append(CaptionRun(plain, bold: style.bold, italic: style.italic, underline: style.underline,
                                   strikethrough: style.strike, color: isWhite ? nil : style.color,
                                   scale: abs(scale - 1) < 0.12 ? 1 : scale))
        }

        var index = text.startIndex
        while index < text.endIndex {
            guard text[index] == "{", let close = text[index...].firstIndex(of: "}") else {
                buffer.append(text[index])
                index = text.index(after: index)
                continue
            }
            flush()
            for tag in overrides(text[text.index(after: index)..<close]) {
                switch tag.name {
                case "b": style.bold = (Int(tag.value) ?? 0) != 0
                case "i": style.italic = (Int(tag.value) ?? 0) != 0
                case "u": style.underline = (Int(tag.value) ?? 0) != 0
                case "s": style.strike = (Int(tag.value) ?? 0) != 0
                case "fs": if let size = Double(tag.value), size > 0 { style.size = size }
                case "c", "1c": style.color = color(tag.value) ?? initial.color
                case "an": placement.alignment = Int(tag.value).flatMap { (1...9).contains($0) ? $0 : nil } ?? placement.alignment
                case "a": placement.alignment = Int(tag.value).map(legacyAlignment) ?? placement.alignment
                case "pos", "move":
                    let numbers = tag.value.trimmingCharacters(in: CharacterSet(charactersIn: "()")).split(separator: ",")
                        .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                    if numbers.count >= 2, width > 0, height > 0 {
                        placement.x = min(max(numbers[0] / width, 0), 1)
                        placement.y = min(max(numbers[1] / height, 0), 1)
                    }
                case "p": drawing = (Int(tag.value) ?? 0) != 0
                case "r": style = styles[tag.value] ?? initial
                default: break
                }
            }
            index = text.index(after: close)
        }
        flush()
        return (InlineMarkup.trimmed(runs), placement)
    }

    /// Splits `\an8\pos(1,2)\c&HFF&` into names and values.
    static func overrides(_ block: Substring) -> [(name: String, value: String)] {
        block.split(separator: "\\").compactMap { part in
            let text = part.trimmingCharacters(in: .whitespaces)
            for name in ["pos", "move", "fs", "an", "1c", "c", "b", "i", "u", "s", "a", "p", "r"] where text.hasPrefix(name) {
                let value = String(text.dropFirst(name.count))
                // `\bord`, `\fscx`, `\shad` and friends share first letters with the ones handled here.
                if name != "r", let next = value.first, next.isLetter { continue }
                return (name, value)
            }
            return nil
        }
    }

    private static func fields(_ value: String) -> [String] {
        value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
    }

    private static func isOn(_ value: String?) -> Bool { (value.flatMap(Int.init) ?? 0) != 0 }

    /// ASS writes colours as &HAABBGGRR, or as a decimal in old files.
    static func color(_ value: String) -> CaptionColor? {
        let trimmed = value.trimmingCharacters(in: CharacterSet(charactersIn: "&Hh "))
        let isHex = value.uppercased().contains("H")
        guard let number = isHex ? UInt32(trimmed, radix: 16) : UInt32(bitPattern: Int32(trimmed) ?? 0xFFFFFF) else { return nil }
        return CaptionColor(red: UInt8(number & 0xFF), green: UInt8(number >> 8 & 0xFF), blue: UInt8(number >> 16 & 0xFF))
    }

    static func legacyAlignment(_ value: Int) -> Int {
        [1: 1, 2: 2, 3: 3, 5: 7, 6: 8, 7: 9, 9: 4, 10: 5, 11: 6][value] ?? 2
    }
}

// MARK: - TTML

final class TTMLParser: NSObject, XMLParserDelegate {
    private var captions: [Caption] = []
    private var runs: [CaptionRun] = []
    private var timing: (Double, Double)?
    private var stack: [(italic: Bool, bold: Bool, underline: Bool, color: CaptionColor?)] = [(false, false, false, nil)]
    private var tickRate = 1.0, frameRate = 30.0
    private var isTop = false

    static func parse(_ text: String) -> [Caption] {
        let delegate = TTMLParser()
        let parser = XMLParser(data: Data(text.utf8))
        parser.delegate = delegate
        parser.parse()
        return delegate.captions
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String]) {
        let name = elementName.split(separator: ":").last.map(String.init) ?? elementName
        func value(_ key: String) -> String? { attributes.first { $0.key == key || $0.key.hasSuffix(":" + key) }?.value }
        switch name {
        case "tt":
            tickRate = value("tickRate").flatMap(Double.init) ?? tickRate
            frameRate = value("frameRate").flatMap(Double.init) ?? frameRate
        case "p", "span":
            if name == "p" {
                runs = []
                isTop = value("region")?.lowercased().contains("top") ?? false
                let start = value("begin").flatMap(time) ?? 0
                let end = value("end").flatMap(time) ?? value("dur").flatMap(time).map { start + $0 }
                timing = end.map { (start, $0) }
            }
            var style = stack.last ?? (false, false, false, nil)
            if let font = value("fontStyle") { style.italic = font == "italic" }
            if let weight = value("fontWeight") { style.bold = weight == "bold" }
            if let decoration = value("textDecoration") { style.underline = decoration == "underline" }
            if let tint = value("color") { style.color = InlineMarkup.named[tint.lowercased()] ?? InlineMarkup.hex(tint) }
            stack.append(style)
        case "br": runs.append(CaptionRun("\n"))
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard timing != nil, let style = stack.last else { return }
        let text = string.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        guard !text.isEmpty else { return }
        runs.append(CaptionRun(text, bold: style.bold, italic: style.italic, underline: style.underline, color: style.color))
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        let name = elementName.split(separator: ":").last.map(String.init) ?? elementName
        guard name == "p" || name == "span" else { return }
        if stack.count > 1 { stack.removeLast() }
        guard name == "p", let timing else { return }
        captions.append(Caption(id: captions.count, start: timing.0, end: timing.1, runs: InlineMarkup.trimmed(runs),
                                placement: isTop ? CaptionPlacement(alignment: 8) : nil))
        self.timing = nil
    }

    private func time(_ value: String) -> Double? {
        if value.hasSuffix("ms") { return Double(value.dropLast(2)).map { $0 / 1000 } }
        if value.hasSuffix("t") { return Double(value.dropLast()).map { $0 / max(tickRate, 1) } }
        if value.hasSuffix("s") { return Double(value.dropLast()) }
        if value.hasSuffix("m") { return Double(value.dropLast()).map { $0 * 60 } }
        if value.hasSuffix("h") { return Double(value.dropLast()).map { $0 * 3600 } }
        let parts = value.split(separator: ":")
        if parts.count == 4, let frames = Double(parts[3]) {
            return SubtitleParser.seconds(Substring(parts[0...2].joined(separator: ":"))).map { $0 + frames / max(frameRate, 1) }
        }
        return SubtitleParser.seconds(Substring(value))
    }
}

// MARK: - MicroDVD

enum MicroDVDParser {
    static func parse(_ text: String, framesPerSecond: Double) -> [Caption] {
        var fps = framesPerSecond
        var captions: [Caption] = []
        for line in text.split(separator: "\n") {
            guard let head = line.range(of: #"^\{\d+\}\{\d+\}"#, options: .regularExpression) else { continue }
            let numbers = line[head].split(whereSeparator: { "{}".contains($0) }).compactMap { Double($0) }
            var body = String(line[head.upperBound...])
            // Files often start with their frame rate as the first caption.
            if captions.isEmpty, numbers.first.map({ $0 <= 1 }) == true, let declared = Double(body), (10...120).contains(declared) {
                fps = declared
                continue
            }
            let italic = body.range(of: #"(?i)\{y:i\}"#, options: .regularExpression) != nil
            body = body.replacingOccurrences(of: #"\{[^}]*\}"#, with: "", options: .regularExpression).replacingOccurrences(of: "|", with: "\n")
            guard numbers.count == 2, fps > 0 else { continue }
            captions.append(Caption(id: captions.count, start: numbers[0] / fps, end: numbers[1] / fps, runs: [CaptionRun(body, italic: italic)]))
        }
        return captions
    }
}
