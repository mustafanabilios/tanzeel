// swift-tools-version: 6.2
import PackageDescription

// Merula, the player, as a module of Tanzeel. Its sources are written by scripts/sync_merula.sh (see VENDORED.md).
let package = Package(
    name: "Merula",
    platforms: [.iOS("26.0")],
    products: [.library(name: "Merula", targets: ["Merula"])],
    dependencies: [
        // The exact version Merula itself is tested with; the sync keeps it in step.
        .package(url: "https://github.com/superuser404notfound/AetherEngine", exact: "7.87.0"),
    ],
    targets: [
        .target(name: "SahraCore"),
        .target(
            name: "Merula",
            dependencies: ["SahraCore", .product(name: "AetherEngine", package: "AetherEngine")],
            resources: [.copy("Resources/Acknowledgements.txt")],
            swiftSettings: [
                // The same rules Merula's own project builds with.
                .defaultIsolation(MainActor.self),
                .enableUpcomingFeature("DisableOutwardActorInference"),
                .enableUpcomingFeature("GlobalActorIsolatedTypesUsability"),
                .enableUpcomingFeature("InferIsolatedConformances"),
                .enableUpcomingFeature("InferSendableFromCaptures"),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
