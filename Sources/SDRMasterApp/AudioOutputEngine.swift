import AVFoundation
import Foundation

/// Plays decoded 48 kHz stereo Float32 PCM audio via AVAudioEngine with volume and mute controls.
public final class AudioOutputEngine {
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let format: AVAudioFormat
    private let queue = DispatchQueue(label: "com.sdr1seg.audio")
    private var started = false
    private var pendingBuffers = 0
    private let maxPendingBuffers = 24

    public var volume: Float = 0.85 {
        didSet { updateGain() }
    }
    public var isMuted: Bool = false {
        didSet { updateGain() }
    }

    public init() {
        self.format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48000,
            channels: 2,
            interleaved: false
        )!
        engine.attach(playerNode)
        engine.connect(playerNode, to: engine.mainMixerNode, format: format)
        updateGain()
    }

    deinit {
        stop()
    }

    private func updateGain() {
        playerNode.volume = isMuted ? 0.0 : volume
    }

    public func start() {
        queue.async { [weak self] in
            guard let self, !self.started else { return }
            do {
                try self.engine.start()
                self.playerNode.play()
                self.started = true
            } catch {
                self.started = false
            }
        }
    }

    public func stop() {
        queue.sync {
            playerNode.stop()
            engine.stop()
            pendingBuffers = 0
            started = false
        }
    }

    public func reset() {
        queue.async { [weak self] in
            guard let self else { return }
            self.playerNode.stop()
            self.pendingBuffers = 0
            if self.started {
                self.playerNode.play()
            }
        }
    }

    public func enqueueInterleavedStereo(_ ptr: UnsafePointer<Float>, frameCount: Int) {
        guard frameCount > 0 else { return }
        let total = frameCount * 2
        let copy = Array(UnsafeBufferPointer(start: ptr, count: total))

        queue.async { [weak self] in
            guard let self else { return }
            if !self.started {
                do {
                    try self.engine.start()
                    self.playerNode.play()
                    self.started = true
                } catch {
                    return
                }
            }
            // Drop oldest overflow if queue builds up too far (keep latency tight)
            if self.pendingBuffers >= self.maxPendingBuffers {
                return
            }
            guard let pcm = AVAudioPCMBuffer(pcmFormat: self.format, frameCapacity: AVAudioFrameCount(frameCount)),
                  let ch0 = pcm.floatChannelData?[0],
                  let ch1 = pcm.floatChannelData?[1] else { return }
            pcm.frameLength = AVAudioFrameCount(frameCount)
            for i in 0..<frameCount {
                ch0[i] = copy[2 * i]
                ch1[i] = copy[2 * i + 1]
            }
            self.pendingBuffers += 1
            self.playerNode.scheduleBuffer(pcm) { [weak self] in
                self?.queue.async {
                    if let s = self, s.pendingBuffers > 0 {
                        s.pendingBuffers -= 1
                    }
                }
            }
        }
    }
}
