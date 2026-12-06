// swift-tools-version: 6.0
import PackageDescription

// Relative paths: .headerSearchPath is relative to the target directory
// (Sources/CFreeRDP), while unsafeFlags are relative to the package root.
let vendorIncludeTarget = "../../vendor/include"
let vendorIncludePackage = "vendor/include"
let vendorLibPackage = "vendor/lib"

let package = Package(
    name: "Redeep",
    platforms: [.macOS("27.2")],
    products: [
        .executable(name: "Redeep", targets: ["Redeep"]),
    ],
    targets: [
        // --- C shim around the vendored FreeRDP static libraries -------------
        .target(
            name: "CFreeRDP",
            dependencies: [],
            cSettings: [
                .headerSearchPath(vendorIncludeTarget, .when(platforms: [.macOS])),
                .unsafeFlags(["-I", vendorIncludePackage]),
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-L", vendorLibPackage,
                    "-lfreerdp-client3",
                    "-lfreerdp3",
                    "-lwinpr3",
                    "-lssl",
                    "-lcrypto",
                    "-ljansson",
                    "-luriparser",
                    "-lz",
                ]),
                .linkedFramework("AppKit"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Foundation"),
                .linkedFramework("Carbon"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("IOKit"),
            ]
        ),
        // --- Swift core (session logic, rendering, input) ---------------------
        .target(
            name: "RedeepCore",
            dependencies: ["CFreeRDP"],
            path: "Sources/RedeepCore"
        ),
        // --- SwiftUI app ------------------------------------------------------
        .executableTarget(
            name: "Redeep",
            dependencies: ["RedeepCore"],
            path: "Sources/Redeep"
        ),
        // --- Tests ------------------------------------------------------------
        .testTarget(
            name: "RedeepCoreTests",
            dependencies: ["RedeepCore"],
            path: "Tests/RedeepCoreTests"
        ),
    ]
)
