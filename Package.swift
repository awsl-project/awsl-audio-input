// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "AwslVoiceInput",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(
            name: "AwslVoiceInput",
            targets: ["AwslVoiceInput"]
        ),
        .executable(
            name: "SenseVoiceSwiftSmokeTest",
            targets: ["SenseVoiceSwiftSmokeTest"]
        ),
    ],
    targets: [
        .systemLibrary(
            name: "CSherpaOnnx",
            path: "Sources/CSherpaOnnx"
        ),
        .executableTarget(
            name: "AwslVoiceInput",
            dependencies: ["CSherpaOnnx"],
            path: "Sources/AwslVoiceInput",
            linkerSettings: [
                .unsafeFlags([
                    "-L.backend-venv/lib/python3.12/site-packages/sherpa_onnx/lib",
                    "-lsherpa-onnx-c-api",
                    "-Xlinker", "-rpath",
                    "-Xlinker", ".backend-venv/lib/python3.12/site-packages/sherpa_onnx/lib",
                    "-Xlinker", "-rpath",
                    "-Xlinker", "@executable_path/../Frameworks",
                ]),
            ]
        ),
        .executableTarget(
            name: "SenseVoiceSwiftSmokeTest",
            dependencies: ["CSherpaOnnx"],
            path: "Tools/SenseVoiceSwiftSmokeTest",
            linkerSettings: [
                .unsafeFlags([
                    "-L.backend-venv/lib/python3.12/site-packages/sherpa_onnx/lib",
                    "-lsherpa-onnx-c-api",
                    "-Xlinker", "-rpath",
                    "-Xlinker", ".backend-venv/lib/python3.12/site-packages/sherpa_onnx/lib",
                ]),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
