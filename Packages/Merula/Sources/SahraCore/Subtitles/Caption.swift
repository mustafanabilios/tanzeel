import Foundation

public struct CaptionColor: Sendable, Hashable, Codable {
    public var red: UInt8, green: UInt8, blue: UInt8
    public init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

/// A stretch of text with one look.
public struct CaptionRun: Sendable, Hashable {
    public var text: String
    public var bold = false
    public var italic = false
    public var underline = false
    public var strikethrough = false
    public var color: CaptionColor?
    /// Size next to the file's normal dialogue.
    public var scale: Double = 1

    public init(_ text: String, bold: Bool = false, italic: Bool = false, underline: Bool = false,
                strikethrough: Bool = false, color: CaptionColor? = nil, scale: Double = 1) {
        self.text = text
        self.bold = bold
        self.italic = italic
        self.underline = underline
        self.strikethrough = strikethrough
        self.color = color
        self.scale = scale
    }
}

/// Where a caption asks to be. Alignment follows the number pad: 1 bottom left, 5 centre, 9 top right.
public struct CaptionPlacement: Sendable, Hashable {
    public var alignment: Int
    /// Anchor in the picture, 0 to 1 on both axes.
    public var x: Double?
    public var y: Double?

    public init(alignment: Int = 2, x: Double? = nil, y: Double? = nil) {
        self.alignment = (1...9).contains(alignment) ? alignment : 2
        self.x = x
        self.y = y
    }

    public var isDefault: Bool { alignment == 2 && x == nil && y == nil }
}

public struct Caption: Sendable, Hashable, Identifiable {
    public var id: Int
    public var start: Double
    public var end: Double
    public var runs: [CaptionRun]
    public var placement: CaptionPlacement?

    public init(id: Int, start: Double, end: Double, runs: [CaptionRun], placement: CaptionPlacement? = nil) {
        self.id = id
        self.start = start
        self.end = end
        self.runs = runs
        self.placement = placement
    }

    public var text: String { runs.map(\.text).joined() }
}

public enum TextDirection {
    /// Direction of the first letter that has one.
    public static func isRightToLeft(_ text: String) -> Bool {
        for scalar in text.unicodeScalars where scalar.properties.isAlphabetic {
            return (0x0590...0x08FF).contains(scalar.value) || (0xFB1D...0xFDFF).contains(scalar.value)
                || (0xFE70...0xFEFF).contains(scalar.value)
        }
        return false
    }
}

/// Finds the captions for a moment without scanning the whole file.
public struct CaptionTimeline: Sendable {
    public let captions: [Caption]
    /// Longest caption, which bounds how far back a lookup has to go.
    private let longest: Double

    public init(_ captions: [Caption]) {
        self.captions = captions.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
        longest = captions.map { $0.end - $0.start }.max() ?? 0
    }

    public var isEmpty: Bool { captions.isEmpty }

    /// `offset` moves captions later when positive.
    public func active(at time: Double, offset: Double = 0) -> [Caption] {
        let t = time - offset
        guard t.isFinite, !captions.isEmpty else { return [] }
        var low = 0, high = captions.count
        while low < high {
            let mid = (low + high) / 2
            if captions[mid].start <= t { low = mid + 1 } else { high = mid }
        }
        var found: [Caption] = []
        var index = low - 1
        while index >= 0, captions[index].start >= t - longest {
            if captions[index].end > t { found.append(captions[index]) }
            index -= 1
        }
        return found.reversed()
    }

    /// Start of the caption before or after a moment, for lining up a delay by ear.
    public func start(after time: Double, offset: Double = 0) -> Double? {
        captions.first { $0.start + offset > time + 0.05 }.map { $0.start + offset }
    }
}
