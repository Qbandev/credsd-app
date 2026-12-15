// swift-tools-version: 5.10
import PackageDescription

var products: [Product] = [
    .library(name: "CredsdAppCore", targets: ["CredsdAppCore"]),
    .executable(name: "credsd-app", targets: ["CredsdAppCLI"]),
]

var targets: [Target] = [
    .target(
        name: "CredsdAppCore",
        path: "Sources/CredsdAppCore"
    ),
    .executableTarget(
        name: "CredsdAppCLI",
        dependencies: ["CredsdAppCore"],
        path: "Sources/CredsdAppCLI"
    ),
    .testTarget(
        name: "CredsdAppCoreTests",
        dependencies: ["CredsdAppCore"],
        path: "Tests/CredsdAppCoreTests"
    ),
]

#if os(macOS)
products.append(
    .executable(name: "CredsdAppApp", targets: ["CredsdAppApp"])
)
targets.append(
    .executableTarget(
        name: "CredsdAppApp",
        dependencies: ["CredsdAppCore"],
        path: "Sources/CredsdAppApp"
    )
)
#endif

let package = Package(
    name: "credsd-app",
    platforms: [
        .macOS(.v14),
    ],
    products: products,
    // Zero third-party dependencies: only Apple frameworks.
    dependencies: [],
    targets: targets
)
