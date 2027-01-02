// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Adinize",
    platforms: [.iOS(.v13), .macOS(.v10_15)],
    products: [
        .library(name: "Adinize", targets: ["Adinize"])
    ],
    targets: [
        .target(name: "Adinize", resources: [.process("PrivacyInfo.xcprivacy")]),
        .testTarget(name: "AdinizeTests", dependencies: ["Adinize"])
    ]
)
