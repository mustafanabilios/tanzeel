import SwiftUI

/// The fold of an iPhone Duo, while the phone is partly folded. Flat, closed, and on every other device there is none.
nonisolated struct Fold: Equatable, Sendable {
    /// The strip to keep clear, in the coordinates of the view that asked.
    let frame: CGRect
    /// Runs from left to right: the phone stands on a table like a small laptop. Otherwise it is held like a book.
    let isHorizontal: Bool
}

extension GeometryProxy {
    var fold: Fold? {
        // The API came with the iOS 27.1 SDK. The project passes the SDK's version as a flag, so older Xcodes can still build.
        #if SDK_270100 || SDK_270200 || SDK_270300 || SDK_270400
        if #available(iOS 27.1, *), let region = reservedRegions(kind: .division).first(where: { $0.isActive }) {
            let frame = region.frame
            return Fold(frame: frame, isHorizontal: frame.width > frame.height)
        }
        #endif
        #if DEBUG
        return LaunchOptions.fold(in: size)
        #else
        return nil
        #endif
    }
}
