import AppKit
import CoreGraphics
import SwiftUI

/// High-efficiency CALayer-backed NSView for displaying live 1seg decoded video frames.
public final class VideoCanvasNSView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.contentsGravity = .resizeAspect
        layer?.magnificationFilter = .trilinear
        layer?.minificationFilter = .trilinear
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func render(_ image: CGImage?) {
        DispatchQueue.main.async { [weak self] in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self?.layer?.contents = image
            CATransaction.commit()
        }
    }
}

public struct VideoDisplayView: NSViewRepresentable {
    public let canvas: VideoCanvasNSView

    public init(canvas: VideoCanvasNSView) {
        self.canvas = canvas
    }

    public func makeNSView(context: Context) -> VideoCanvasNSView {
        canvas
    }

    public func updateNSView(_ nsView: VideoCanvasNSView, context: Context) {}
}
