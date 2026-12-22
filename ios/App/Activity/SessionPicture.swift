import AVFoundation
import AVKit
import SwiftUI

struct SessionPictureFrame: Equatable {
    var title: String
    var phase: String
    var body: String
    var followTail = false

    init(title: String = "Codeg", phase: String = "会话画中画", body: String = "等待下一条进度…") {
        self.title = String(title.prefix(80))
        self.phase = phase
        self.body = String(body.prefix(160))
    }

    init(_ signal: ActivitySignal) {
        let waiting = signal.state == CodegActivityState.waiting
        let phase = signal.detail?.phase ?? signal.phaseLabel
        var text = signal.summaryText
        if waiting {
            text = "请在灵动岛或会话中确认"
        } else if signal.state == CodegActivityState.running {
            if let file = signal.detail?.tool {
                text = file
                if let add = signal.detail?.additions, let remove = signal.detail?.deletions {
                    text += "   +\(add)  −\(remove)"
                }
                if !signal.summaryText.isEmpty { text += "\n" + signal.summaryText }
            } else if let command = signal.commandDescription { text = command }
        }
        self.init(title: signal.sessionTitle, phase: phase, body: text.isEmpty ? phase : text)
        followTail = signal.state == CodegActivityState.running && signal.detail?.tool == nil && signal.commandDescription == nil
    }

    @MainActor
    func sample() -> CMSampleBuffer? {
        let width = 640, height = 320
        let options = [kCVPixelBufferIOSurfacePropertiesKey: [:] as NSDictionary] as CFDictionary
        var output: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, options, &output) == kCVReturnSuccess,
              let output, CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else { return nil }
        do {
            defer { CVPixelBufferUnlockBaseAddress(output, []) }
            guard let context = CGContext(data: CVPixelBufferGetBaseAddress(output), width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(output), space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(context)
            defer { UIGraphicsPopContext() }
            UIColor(white: 0.07, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            func draw(_ value: String, y: CGFloat, height: CGFloat, font: UIFont, color: UIColor) {
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineBreakMode = .byWordWrapping
                (value as NSString).draw(with: CGRect(x: 32, y: y, width: 576, height: height),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                    attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph], context: nil)
            }
            draw("Codeg  ·  " + phase, y: 22, height: 38, font: .systemFont(ofSize: 26, weight: .semibold), color: .systemOrange)
            draw(title, y: 66, height: 45, font: .systemFont(ofSize: 34, weight: .semibold), color: .white)
            let rows = IslandTextFlow.lines(body, width: 576, fontSize: 32, fullRows: 4,
                                             buttons: nil, followTail: followTail)
            for (index, row) in rows.enumerated() {
                draw(row.text, y: 124 + CGFloat(index * 42), height: 42, font: .systemFont(ofSize: 32),
                     color: UIColor(white: 0.91, alpha: 1))
            }
        }
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: output,
                                                            formatDescriptionOut: &format) == noErr, let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                         decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: output, formatDescription: format,
            sampleTiming: &timing, sampleBufferOut: &sample) == noErr, let sample else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        return sample
    }
}

/// A user-started live progress display. No microphone tap is installed by the picture controller.
@MainActor
final class SessionPicture: NSObject, ObservableObject, AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
    @Published private(set) var showing = false
    @Published private(set) var active = false
    @Published var issue: String?
    private var frame = SessionPictureFrame()
    private var voice: IslandVoice?
    private var controller: AVPictureInPictureController?
    private weak var layer: AVSampleBufferDisplayLayer?
    private var startup: Task<Void, Never>?
    private var paused = false

    func update(_ signal: ActivitySignal) {
        let next = SessionPictureFrame(signal)
        guard frame != next else { return }
        frame = next
        if voice == nil { render() }
    }

    func overlay(_ value: IslandVoice?) {
        voice = value
        render()
    }

    func toggle() {
        if showing { stop(); return }
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            issue = "当前设备不支持画中画"; return
        }
        issue = nil
        showing = true
    }

    func attach(_ layer: AVSampleBufferDisplayLayer) {
        guard showing, controller == nil else { return }
        self.layer = layer
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let pip = AVPictureInPictureController(contentSource: source)
        controller = pip
        pip.delegate = self
        pip.requiresLinearPlayback = true
        render()
        startup = Task { [weak self, weak pip] in
            guard let self, let pip else { return }
            do { try await Self.prepareAudioSession() }
            catch {
                guard self.controller === pip else { return }
                self.fail("音频会话不可用，请结束其他通话后再试", code: (error as NSError).code)
                return
            }
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, self.controller === pip else { return }
                if pip.isPictureInPicturePossible {
                    pip.startPictureInPicture()
                    return
                }
            }
            self.fail("画中画暂不可用，请确认系统设置并关闭其他小窗", code: -1)
        }
    }

    private static func prepareAudioSession() async throws {
        let canRecord = AVAudioApplication.shared.recordPermission == .granted
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            CodegAudioHardwareQueue.shared.async {
                do {
                    let audio = AVAudioSession.sharedInstance()
                    if audio.category != .playAndRecord {
                        if canRecord {
                            try audio.setCategory(.playAndRecord, mode: .default, options: AudioGraph.recordingOptions)
                        } else { try audio.setCategory(.playback, options: [.mixWithOthers]) }
                    }
                    try audio.setActive(true)
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func render() {
        guard showing, !paused, let layer else { return }
        if layer.status == .failed || layer.requiresFlushToResumeDecoding { layer.flush() }
        var current = frame
        if let voice {
            current.phase = voice.stage == .recording ? "正在录音" : "语音"
            current.body = voice.text
            current.followTail = voice.stage == .recording
        }
        if let sample = current.sample() { layer.enqueue(sample) }
    }

    func reset() {
        stop()
        frame = SessionPictureFrame()
        voice = nil
        issue = nil
    }

    func stop() {
        startup?.cancel()
        startup = nil
        controller?.delegate = nil
        controller?.stopPictureInPicture()
        controller = nil
        layer?.flushAndRemoveImage()
        layer = nil
        showing = false
        active = false
        paused = false
    }

    private func fail(_ message: String, code: Int) {
        ClientLog.shared.record("pip", "failed code=\(code)")
        stop()
        issue = message
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ pip: AVPictureInPictureController) {
        guard controller === pip else { return }
        active = true
        render()
        ClientLog.shared.record("pip", "started")
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pip: AVPictureInPictureController) {
        guard controller === pip else { return }
        ClientLog.shared.record("pip", "stopped")
        stop()
    }

    func pictureInPictureController(_ pip: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        guard controller === pip else { return }
        fail("系统未能启动画中画，请稍后重试", code: (error as NSError).code)
    }

    func pictureInPictureController(_ pip: AVPictureInPictureController, setPlaying playing: Bool) {
        paused = !playing
        if playing { render() }
        pip.invalidatePlaybackState()
    }
    func pictureInPictureControllerTimeRangeForPlayback(_ pip: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }
    func pictureInPictureControllerIsPlaybackPaused(_ pip: AVPictureInPictureController) -> Bool { paused }
    func pictureInPictureController(_ pip: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}
    func pictureInPictureController(_ pip: AVPictureInPictureController, skipByInterval interval: CMTime,
                                    completionHandler: @escaping () -> Void) { completionHandler() }
}

private struct PictureSource: UIViewRepresentable {
    final class Player: UIView {
        override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    }
    let picture: SessionPicture
    func makeUIView(context: Context) -> Player {
        let view = Player()
        if let layer = view.layer as? AVSampleBufferDisplayLayer {
            picture.attach(layer)
        }
        return view
    }
    func updateUIView(_ view: Player, context: Context) {}
}

struct SessionPicturePanel: View {
    @ObservedObject var picture: SessionPicture
    var body: some View {
        if picture.showing {
            HStack(spacing: 10) {
                PictureSource(picture: picture).frame(width: 124, height: 62).clipShape(RoundedRectangle(cornerRadius: 9))
                Text(picture.active ? "会话画中画已开启，可拖到屏幕边缘。" : "正在开启会话画中画…")
                    .font(CodegTheme.caption).frame(maxWidth: .infinity, alignment: .leading)
                Button("关闭") { picture.stop() }.frame(minHeight: 44)
            }
        } else if let issue = picture.issue {
            HStack {
                Text(issue).font(CodegTheme.caption)
                Spacer()
                Button("关闭") { picture.issue = nil }.frame(minHeight: 44)
            }
        }
    }
}
