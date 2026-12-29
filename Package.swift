// swift-tools-version: 5.9
import Foundation
import PackageDescription

let brewPrefix = FileManager.default.fileExists(atPath: "/opt/homebrew/opt/librtlsdr")
    ? "/opt/homebrew"
    : "/usr/local"

let package = Package(
    name: "SDRMaster",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "SDRMasterCore", targets: ["SDRMasterCore"]),
        .executable(name: "SDRMasterApp", targets: ["SDRMasterApp"]),
        .executable(name: "sdrmaster-cli", targets: ["SDRMasterCLI"]),
    ],
    targets: [
        .target(
            name: "CIsdbtDemod",
            path: "Sources/CIsdbtDemod",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-I\(brewPrefix)/opt/librtlsdr/include", "-I\(brewPrefix)/opt/ffmpeg/include", "-O3"])
            ],
            cxxSettings: [
                .unsafeFlags(["-I\(brewPrefix)/opt/librtlsdr/include", "-I\(brewPrefix)/opt/ffmpeg/include", "-O3"])
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-L\(brewPrefix)/opt/librtlsdr/lib",
                    "-L\(brewPrefix)/opt/ffmpeg/lib",
                    "-Xlinker", "-rpath", "-Xlinker", "\(brewPrefix)/opt/librtlsdr/lib",
                    "-Xlinker", "-rpath", "-Xlinker", "\(brewPrefix)/opt/ffmpeg/lib",
                ]),
                .linkedLibrary("rtlsdr"),
                .linkedLibrary("avfilter"),
                .linkedLibrary("avformat"),
                .linkedLibrary("avcodec"),
                .linkedLibrary("avutil"),
                .linkedLibrary("swscale"),
                .linkedLibrary("swresample"),
                .linkedFramework("Accelerate"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("AppKit"),
            ]
        ),
        .target(
            name: "SDRMasterCore",
            dependencies: ["CIsdbtDemod"],
            path: "Sources/SDRMasterCore"
        ),
        .executableTarget(
            name: "SDRMasterApp",
            dependencies: ["SDRMasterCore"],
            path: "Sources/SDRMasterApp",
            resources: [
                .copy("Resources/ne_50m_land.bin"),
                .copy("Resources/AppIcon.icns"),
            ]
        ),
        .executableTarget(
            name: "SDRMasterCLI",
            dependencies: ["SDRMasterCore"],
            path: "Sources/SDRMasterCLI"
        ),
    ],
    cxxLanguageStandard: .cxx17
)
