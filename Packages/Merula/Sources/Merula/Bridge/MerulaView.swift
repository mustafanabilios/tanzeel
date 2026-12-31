import SwiftData
import SwiftUI

/// Merula's screens, for Tanzeel's cover.
public struct MerulaView: View {
    private let merula = Merula.shared
    @Environment(\.dismiss) private var dismiss

    public init() {}

    public var body: some View {
        if let model = merula.model {
            Group {
                if !merula.isLibraryShown, model.player.item?.isAudio == true {
                    ListeningScreen()
                } else {
                    RootView()
                }
            }
            .environment(model)
            .environment(model.preferences)
            .environment(model.library)
            .environment(model.player)
            .modelContainer(model.container)
            .tint(Theme.Colors.accent)
            .preferredColorScheme(model.preferences.appearance.colorScheme)
            // Opened for one film: when that closes, Merula has nothing more to show.
            .onChange(of: model.player.isPlayerPresented) { _, shown in
                if !shown, !merula.isLibraryShown { merula.close() }
            }
        }
    }
}
