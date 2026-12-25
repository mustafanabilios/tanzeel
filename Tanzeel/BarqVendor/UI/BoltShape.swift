import SwiftUI

/// Barq's bolt, the same one as on the icon, drawn in a square.
struct BoltShape: Shape {
    /// In a square of 24.
    static let points: [CGPoint] = [(13.5, 2), (4, 13.5), (10.5, 13.5), (9.5, 22), (20, 9.5), (13.4, 9.5)].map { CGPoint(x: $0.0, y: $0.1) }

    func path(in rect: CGRect) -> Path { Self.path(in: rect) }

    static func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let origin = CGPoint(x: rect.midX - side / 2, y: rect.midY - side / 2)
        return Path { path in
            path.addLines(points.map { CGPoint(x: origin.x + $0.x / 24 * side, y: origin.y + $0.y / 24 * side) })
            path.closeSubpath()
        }
    }
}
