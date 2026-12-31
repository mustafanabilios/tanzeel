import Foundation

/// Turns subtitle bytes into text. Old Arabic files are rarely UTF-8, so the language is a hint.
public enum SubtitleText {
    public static func decode(_ data: Data, language: String? = nil) -> String? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(data: data.dropFirst(3), encoding: .utf8) }
        if data.starts(with: [0xFF, 0xFE]) { return String(data: data.dropFirst(2), encoding: .utf16LittleEndian) }
        if data.starts(with: [0xFE, 0xFF]) { return String(data: data.dropFirst(2), encoding: .utf16BigEndian) }
        if let utf16 = bomlessUTF16(data) { return utf16 }
        if let text = String(data: data, encoding: .utf8) { return text }

        if let hinted = codePage(for: language), let text = String(data: data, encoding: hinted) { return text }
        // No usable hint: keep the reading with the most plausible letters.
        let candidates: [String.Encoding] = [windows(1256), .windowsCP1251, .windowsCP1252]
        let ranked = candidates.compactMap { encoding -> (String, Double)? in
            guard let text = String(data: data, encoding: encoding) else { return nil }
            return (text, plausibility(text, as: encoding))
        }
        return ranked.max { $0.1 < $1.1 }?.0 ?? String(data: data, encoding: .isoLatin1)
    }

    static func windows(_ page: UInt32) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringConvertWindowsCodepageToEncoding(page)))
    }

    private static func codePage(for language: String?) -> String.Encoding? {
        switch language.map(LanguageTag.base) {
        case "ar", "fa", "ur": windows(1256)
        case "he": windows(1255)
        case "ru", "uk", "bg", "sr", "mk": .windowsCP1251
        case "tr": .windowsCP1254
        case "el": .windowsCP1253
        case "pl", "cs", "hu", "ro", "hr", "sk", "sl": .windowsCP1250
        case "en", "fr", "es", "de", "it", "pt", "nl", "sv", "da", "nb", "fi": .windowsCP1252
        default: nil
        }
    }

    private static func bomlessUTF16(_ data: Data) -> String? {
        let sample = [UInt8](data.prefix(400))
        guard sample.count >= 8 else { return nil }
        let evenZeros = stride(from: 0, to: sample.count, by: 2).filter { sample[$0] == 0 }.count
        let oddZeros = stride(from: 1, to: sample.count, by: 2).filter { sample[$0] == 0 }.count
        let quarter = sample.count / 8
        if oddZeros > quarter, evenZeros < oddZeros / 4 { return String(data: data, encoding: .utf16LittleEndian) }
        if evenZeros > quarter, oddZeros < evenZeros / 4 { return String(data: data, encoding: .utf16BigEndian) }
        return nil
    }

    /// How much a reading looks like real words: Arabic and Cyrillic letters come in runs of their own script,
    /// while accented Latin letters stand alone among plain ones.
    private static func plausibility(_ text: String, as encoding: String.Encoding) -> Double {
        enum Script { case none, plain, arabic, cyrillic, accented, other }
        func script(_ value: UInt32) -> Script {
            switch value {
            case 0x41...0x5A, 0x61...0x7A: .plain
            case 0x0621...0x064A: .arabic
            case 0x0410...0x044F: .cyrillic
            case 0x00C0...0x00FF: .accented
            case 0x80...: .other
            default: .none
            }
        }
        var letters = 0.0, score = 0.0
        var previous = Script.none
        for scalar in text.unicodeScalars.prefix(6000) {
            let now = script(scalar.value)
            switch (previous, now) {
            case (_, .none), (.none, .plain), (.plain, .plain), (.accented, .plain), (.other, .plain): break
            case (.arabic, .plain), (.cyrillic, .plain): score -= 2
            case (.plain, .arabic), (.plain, .cyrillic): letters += 1; score -= 2
            case (_, .arabic), (_, .cyrillic): letters += 1; score += 1
            case (.accented, .accented): letters += 1; score -= 1
            case (_, .accented): letters += 1; score += 0.6
            case (_, .other): letters += 1; score -= 0.5
            }
            previous = now
        }
        return letters == 0 ? 0 : score / letters
    }
}

/// Language codes as files and services write them ("ara", "ar-SA", "Arabic") reduced to one form.
public enum LanguageTag {
    private static let threeLetter: [String: String] = [
        "ara": "ar", "eng": "en", "fre": "fr", "fra": "fr", "spa": "es", "ger": "de", "deu": "de", "ita": "it", "por": "pt",
        "pob": "pt", "rus": "ru", "tur": "tr", "per": "fa", "fas": "fa", "farsi": "fa", "heb": "he", "hin": "hi", "urd": "ur",
        "jpn": "ja", "kor": "ko", "chi": "zh", "zho": "zh", "dut": "nl", "nld": "nl", "swe": "sv", "nor": "nb", "dan": "da",
        "fin": "fi", "pol": "pl", "cze": "cs", "ces": "cs", "gre": "el", "ell": "el", "hun": "hu", "rum": "ro", "ron": "ro",
        "ind": "id", "may": "ms", "msa": "ms", "tha": "th", "vie": "vi", "ukr": "uk", "bul": "bg", "hrv": "hr", "srp": "sr",
    ]
    private static let names: [String: String] = [
        "arabic": "ar", "english": "en", "french": "fr", "spanish": "es", "german": "de", "italian": "it", "portuguese": "pt",
        "russian": "ru", "turkish": "tr", "persian": "fa", "hebrew": "he", "hindi": "hi", "urdu": "ur", "japanese": "ja",
        "korean": "ko", "chinese": "zh", "dutch": "nl", "swedish": "sv", "norwegian": "nb", "danish": "da", "finnish": "fi",
        "polish": "pl", "czech": "cs", "greek": "el", "hungarian": "hu", "romanian": "ro", "indonesian": "id", "malay": "ms",
        "thai": "th", "vietnamese": "vi", "ukrainian": "uk", "العربية": "ar", "عربي": "ar",
    ]

    public static func base(_ tag: String) -> String {
        let lower = tag.lowercased().trimmingCharacters(in: .whitespaces)
        if let name = names[lower] { return name }
        let head = lower.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? lower
        if head == "no" || head == "nn" { return "nb" }
        return threeLetter[head] ?? head
    }

    public static func matches(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b, !a.isEmpty, !b.isEmpty else { return false }
        return base(a) == base(b)
    }

    /// True for a file name part that really names a language ("ar", "eng", "Arabic").
    public static func isKnown(_ tag: String) -> Bool {
        let lower = tag.lowercased()
        return names[lower] != nil || threeLetter[lower] != nil || Set(threeLetter.values).contains(base(lower))
    }
}
