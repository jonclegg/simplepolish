// swift-tools-version:5.9
import PackageDescription

// llama.cpp b13468 with Metal: the release's own iPhone and Mac libraries,
// unchanged, plus an empty iOS Simulator placeholder with the same headers,
// so the Simulator can still build the app (llama.cpp ships no Simulator
// library). Big Polish is compiled out of Simulator builds. Made by
// scripts/bigpolish/package-llama.sh and hosted next to the cleanup model.
let package = Package(
    name: "LlamaCpp",
    platforms: [.iOS(.v17)],
    products: [.library(name: "llama", targets: ["llama"])],
    targets: [
        .binaryTarget(
            name: "llama",
            url: "https://d36t08oi3ecji2.cloudfront.net/frameworks/llama-b13468-ios-simplaceholder.xcframework.zip",
            checksum: "8e2b2f941ac8b955776e7e094fc6b3ec4a62a76ed953b636749beb5a304d4377"
        ),
    ]
)
