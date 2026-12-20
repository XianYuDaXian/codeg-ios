import AVFoundation
import Foundation
import UIKit

/// On-demand background keep-alive for sideloaded / TrollStore / jailbroken devices.
///
/// Activates a silent, non-interrupting audio keep-alive + `UIApplication.beginBackgroundTask`
/// ONLY while an agent turn is actively running/waiting AND the user enabled keep-alive.
/// Automatically releases as soon as all turns finish so battery stays low.
@MainActor
final class BackgroundKeepAlive {
    static let storageKey = "codeg.ios.bgKeepAliveEnabled"

    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.storageKey)
            reconcile()
        }
    }

    private(set) var isRunning = false
    private var activeTaskCount = 0
    private var suspendedForAudio = false
    private var bgTaskId: UIBackgroundTaskIdentifier = .invalid
    private var player: AVAudioPlayer?
    private let audioQueue = CodegAudioHardwareQueue.shared

    init() {
        if UserDefaults.standard.object(forKey: Self.storageKey) == nil {
            self.isEnabled = true
        } else {
            self.isEnabled = UserDefaults.standard.bool(forKey: Self.storageKey)
        }
    }

    func setActiveTaskCount(_ count: Int) {
        activeTaskCount = max(0, count)
        reconcile()
    }

    /// Temporarily yield audio session while recording or playing TTS.
    func setAudioSuspended(_ suspended: Bool) {
        suspendedForAudio = suspended
        reconcile()
    }

    func stop() {
        activeTaskCount = 0
        stopInternal()
    }

    private func reconcile() {
        let shouldRun = isEnabled && activeTaskCount > 0 && !suspendedForAudio
        ClientLog.shared.record("background", "keepAlive=\(shouldRun) tasks=\(activeTaskCount) audio=\(suspendedForAudio)")
        if shouldRun {
            startInternal()
        } else {
            stopInternal()
        }
    }

    private func startInternal() {
        if bgTaskId == .invalid {
            bgTaskId = UIApplication.shared.beginBackgroundTask(withName: "CodegAgentKeepAlive") { [weak self] in
                Task { @MainActor in
                    self?.endBackgroundTaskOnly()
                }
            }
        }
        guard !isRunning else { return }
        isRunning = true
        let wav = Self.silentWavData()
        audioQueue.async { [weak self] in
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try session.setActive(true)
                let audioPlayer = try AVAudioPlayer(data: wav)
                audioPlayer.numberOfLoops = -1
                audioPlayer.volume = 0.0
                audioPlayer.prepareToPlay()
                let ok = audioPlayer.play()
                DispatchQueue.main.async {
                    guard let self else {
                        audioPlayer.stop()
                        return
                    }
                    if ok && self.isRunning {
                        self.player = audioPlayer
                    } else {
                        audioPlayer.stop()
                        self.isRunning = false
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self?.isRunning = false
                }
            }
        }
    }

    private func stopInternal() {
        let existing = player
        player = nil
        isRunning = false
        if let existing {
            audioQueue.async {
                existing.stop()
            }
        }
        endBackgroundTaskOnly()
    }

    private func endBackgroundTaskOnly() {
        if bgTaskId != .invalid {
            UIApplication.shared.endBackgroundTask(bgTaskId)
            bgTaskId = .invalid
        }
    }

    /// Builds a valid 1-second 8kHz mono 16-bit PCM silent WAV in memory (~16 KB).
    private static func silentWavData() -> Data {
        let sampleRate: UInt32 = 8000
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let dataSize: UInt32 = sampleRate * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let chunkSize: UInt32 = 36 + dataSize
        let byteRate: UInt32 = sampleRate * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign: UInt16 = numChannels * (bitsPerSample / 8)

        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        data.append(contentsOf: withUnsafeBytes(of: chunkSize.littleEndian) { Array($0) })
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        data.append(contentsOf: withUnsafeBytes(of: UInt32(16).littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: numChannels.littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: sampleRate.littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: byteRate.littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: blockAlign.littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: bitsPerSample.littleEndian) { Array($0) })
        data.append(contentsOf: "data".utf8)
        data.append(contentsOf: withUnsafeBytes(of: dataSize.littleEndian) { Array($0) })
        data.append(Data(count: Int(dataSize)))
        return data
    }
}
