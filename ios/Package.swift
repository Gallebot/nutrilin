// swift-tools-version: 6.0
// Solo para pruebas en el Mac (`swift test`): compila el código compartido sin el proyecto de Xcode.
import PackageDescription

let package = Package(
    name: "NutrilinCore",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "NutrilinCore", path: "Shared/Core", swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "NutrilinCoreTests", dependencies: ["NutrilinCore"], path: "Tests/NutrilinCoreTests",
                    resources: [.process("Fixtures")], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
