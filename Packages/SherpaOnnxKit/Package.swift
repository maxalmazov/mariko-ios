// swift-tools-version: 5.9
// Local wrapper around the prebuilt sherpa-onnx and onnxruntime iOS xcframeworks.
// Only the two binary archives are downloaded, not the whole sherpa-onnx repository.
// SherpaOnnx.swift is copied from k2-fsa/sherpa-onnx at commit 543a4ad07775f3bfc20ff17610848a23c19eba9f
// (Apache-2.0, see LICENSE) and matches the v2.0.4 xcframework.
import PackageDescription

let package = Package(
    name: "SherpaOnnxKit",
    platforms: [.iOS(.v15)],
    products: [
        .library(name: "SherpaOnnxKit", targets: ["SherpaOnnx"]),
    ],
    targets: [
        .binaryTarget(
            name: "SherpaOnnxIOS",
            url: "https://github.com/k2-fsa/sherpa-onnx/releases/download/xcframework/sherpa-onnx-v2.0.4-ios-static.xcframework.zip",
            checksum: "4a4e58ea56acfb240003cb2fcf15c88117b3afbc75e779ab7fa12c7a005c8979"
        ),
        .binaryTarget(
            name: "OnnxruntimeIOS",
            url: "https://github.com/csukuangfj/onnxruntime-libs/releases/download/v1.28.2/onnxruntime-ios-static-xcframework-1.28.2.xcframework.zip",
            checksum: "2c2299acbb461d26d4bac4bc85985d40e7c7177ed6072703ae0846d88b0b4599"
        ),
        .target(
            name: "SherpaOnnx",
            dependencies: ["SherpaOnnxIOS", "OnnxruntimeIOS"],
            path: "Sources/SherpaOnnx",
            linkerSettings: [.linkedLibrary("c++")]
        ),
    ]
)
