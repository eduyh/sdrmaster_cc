import AppKit
import SDRMasterCore
import SwiftUI

@main
struct SDRMasterApp: App {
    @StateObject private var engine = ReceiverEngine()
    @StateObject private var dataEngine = DataDecoderEngine()
    private let audioEngine = AudioOutputEngine()
    private let videoCanvas = VideoCanvasNSView()

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        if let icon = Self.loadAppIcon() {
            NSApplication.shared.applicationIconImage = icon
        }
    }

    private static func loadAppIcon() -> NSImage? {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        let candidates = [
            Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/AppIcon.icns"),
            Bundle.main.bundleURL.appendingPathComponent("SDRMaster_SDRMasterApp.bundle/AppIcon.icns"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Sources/SDRMasterApp/Resources/AppIcon.icns"),
        ]
        for url in candidates {
            if let img = NSImage(contentsOf: url) {
                return img
            }
        }
        return nil
    }

    var body: some Scene {
        WindowGroup("") {
            ContentView(
                engine: engine,
                dataEngine: dataEngine,
                audioEngine: audioEngine,
                videoCanvas: videoCanvas
            )
            .frame(minWidth: 960, minHeight: 660)
            .onAppear {
                engine.onVideoFrame = { img, _ in
                    videoCanvas.render(img)
                }
                engine.onAudioSamples = { ptr, frames in
                    audioEngine.enqueueInterleavedStereo(ptr, frameCount: frames)
                }
                engine.syncMediaCallbacks()

                dataEngine.onAudioSamples = { ptr, frames in
                    audioEngine.enqueueInterleavedStereo(ptr, frameCount: frames)
                }
                dataEngine.requestDevice = { preferV4 in
                    engine.requestDeviceForData(preferBlogV4: preferV4)
                }
                dataEngine.onDeviceReleased = { idx in
                    engine.releaseDataDevice(index: idx)
                }
                let de = dataEngine
                engine.onSettingsApplied = { s in
                    de.applyLiveSettings(s)
                }
                DispatchQueue.main.async {
                    NSApp.windows.forEach { $0.titleVisibility = .hidden }
                }
                engine.locateStationOnLaunchIfEnabled()
                NSApp.activate(ignoringOtherApps: true)
            }
            .onDisappear {
                dataEngine.stop()
                engine.stopReceiving()
                audioEngine.stop()
            }
        }
        .defaultSize(width: 1120, height: 760)
        .commands {
            CommandGroup(replacing: .sidebar) {}
        }

        Settings {
            SettingsView(engine: engine)
        }
    }
}
