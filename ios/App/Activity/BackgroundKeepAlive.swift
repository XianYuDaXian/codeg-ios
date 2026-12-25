import AVFoundation
import Foundation
import UIKit

@MainActor
protocol BackgroundTaskRuntime {
    var backgroundTimeRemaining: TimeInterval { get }
    func beginBackgroundTask(withName taskName: String?, expirationHandler handler: (() -> Void)?) -> UIBackgroundTaskIdentifier
    func endBackgroundTask(_ identifier: UIBackgroundTaskIdentifier)
}

@MainActor
struct UIKitBackgroundTaskRuntime: BackgroundTaskRuntime {
    var backgroundTimeRemaining: TimeInterval {
        UIApplication.shared.backgroundTimeRemaining
    }

    func beginBackgroundTask(
        withName taskName: String?,
        expirationHandler handler: (() -> Void)?
    ) -> UIBackgroundTaskIdentifier {
        UIApplication.shared.beginBackgroundTask(withName: taskName, expirationHandler: handler)
    }

    func endBackgroundTask(_ identifier: UIBackgroundTaskIdentifier) {
        UIApplication.shared.endBackgroundTask(identifier)
    }
}

@MainActor
protocol BackgroundAudioDriver: AnyObject {
    func start(onFailure: @escaping @MainActor () -> Void)
    func stop(deactivateSession: Bool)
}

@MainActor
final class SilentAVAudioDriver: BackgroundAudioDriver {
    private final class HardwareState {
        var player: AVAudioPlayer?
        var sessionActive = false
    }

    private var generation: UInt64 = 0
    private let audioQueue = CodegAudioHardwareQueue.shared
    private let hardware = HardwareState()

    func start(onFailure: @escaping @MainActor () -> Void) {
        generation &+= 1
        let captured = generation
        let wav = Self.silentWavData()
        let hw = hardware
        let queue = audioQueue
        queue.async { [weak self] in
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try session.setActive(true)
                hw.sessionActive = true
                let audioPlayer = try AVAudioPlayer(data: wav)
                audioPlayer.numberOfLoops = -1
                audioPlayer.volume = 0.0
                audioPlayer.prepareToPlay()
                let ok = audioPlayer.play()
                guard ok else {
                    audioPlayer.stop()
                    if hw.sessionActive {
                        hw.sessionActive = false
                        try? session.setActive(false, options: .notifyOthersOnDeactivation)
                    }
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == captured else { return }
                        onFailure()
                    }
                    return
                }
                hw.player?.stop()
                hw.player = audioPlayer
                Task { @MainActor [weak self] in
                    guard let self, self.generation == captured else {
                        queue.async {
                            if hw.player === audioPlayer {
                                audioPlayer.stop()
                                hw.player = nil
                            }
                            if hw.sessionActive {
                                hw.sessionActive = false
                                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                            }
                        }
                        return
                    }
                }
            } catch {
                if hw.sessionActive {
                    hw.sessionActive = false
                    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                }
                Task { @MainActor [weak self] in
                    guard let self, self.generation == captured else { return }
                    onFailure()
                }
            }
        }
    }

    func stop(deactivateSession: Bool) {
        generation &+= 1
        let hw = hardware
        audioQueue.async {
            if let existing = hw.player {
                existing.stop()
                hw.player = nil
            }
            if deactivateSession && hw.sessionActive {
                hw.sessionActive = false
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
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

/// On-demand background execution & keep-alive for sideloaded / TrollStore / jailbroken devices.
///
/// Decouples UIKit finite background execution time (`beginBackgroundTask`) from silent audio keep-alive:
/// - Requests finite UIKit background time immediately when a turn or lab session starts, independent of
///   audio suspension (recording/TTS) and independent of whether ActivityKit succeeds.
/// - Deduplicates per turn / active period, never holds overlapping assertions, and stops re-requesting
///   after system expiry until a genuinely new turn or active period begins.
/// - Optionally holds the assertion across a bounded terminal-state publish drain before releasing.
@MainActor
final class BackgroundKeepAlive {
    static let storageKey = "codeg.ios.bgKeepAliveEnabled"
    static let audioStorageKey = "codeg.ios.bgAudioKeepAliveEnabled"

    private let defaults: UserDefaults
    private let runtime: any BackgroundTaskRuntime
    private let audio: any BackgroundAudioDriver
    private let log: (String, String) -> Void
    private let terminalGraceNanoseconds: UInt64
    private var lifecycleObservers: [NSObjectProtocol] = []

    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.storageKey)
            guard isEnabled != oldValue else { return }
            reconcile(reason: isEnabled ? "enabled" : "disabled")
        }
    }

    /// Opt-in silent mixed audio keep-alive for extended background updates beyond the ~30s UIKit budget.
    /// Off by default so Codeg never acquires audio focus for keep-alive; when enabled, it only activates
    /// after entering background and immediately deactivates the audio session on foreground or idle.
    var isAudioKeepAliveEnabled: Bool {
        didSet {
            defaults.set(isAudioKeepAliveEnabled, forKey: Self.audioStorageKey)
            guard isAudioKeepAliveEnabled != oldValue else { return }
            reconcileAudio()
        }
    }

    private(set) var isRunning = false
    private(set) var isAppInBackground = false
    private var activeTurnKey: String?
    private var activeActivityCount = 0
    private var isLabActive = false
    private var suspendedForAudio = false

    private var bgTaskId: UIBackgroundTaskIdentifier = .invalid
    private var activeAssertionToken: UInt64 = 0
    private var nextAssertionToken: UInt64 = 0
    private var inActivePeriod = false
    private var expiredInCurrentPeriod = false
    private var lastGrantedTurnKey: String?

    private var pendingReleaseTask: Task<Void, Never>?
    private var releaseGeneration: UInt64 = 0
    private var isProtectingTerminalPublish = false

    var hasActiveBackgroundTask: Bool { bgTaskId != .invalid }
    var hasActiveWork: Bool { activeTurnKey != nil || activeActivityCount > 0 || isLabActive }

    init(
        defaults: UserDefaults = .standard,
        runtime: (any BackgroundTaskRuntime)? = nil,
        audio: (any BackgroundAudioDriver)? = nil,
        terminalGraceNanoseconds: UInt64 = 2_000_000_000,
        initialInBackground: Bool? = nil,
        observeAppLifecycle: Bool = true,
        log: ((String, String) -> Void)? = nil
    ) {
        self.defaults = defaults
        self.runtime = runtime ?? UIKitBackgroundTaskRuntime()
        self.audio = audio ?? SilentAVAudioDriver()
        self.terminalGraceNanoseconds = terminalGraceNanoseconds
        self.log = log ?? { ClientLog.shared.record($0, $1) }
        if defaults.object(forKey: Self.storageKey) == nil {
            self.isEnabled = true
        } else {
            self.isEnabled = defaults.bool(forKey: Self.storageKey)
        }
        self.isAudioKeepAliveEnabled = defaults.bool(forKey: Self.audioStorageKey)
        self.isAppInBackground = initialInBackground ?? (UIApplication.shared.applicationState == .background)
        if observeAppLifecycle {
            let center = NotificationCenter.default
            lifecycleObservers.append(center.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.setAppInBackground(true)
                }
            })
            for name in [UIApplication.willEnterForegroundNotification, UIApplication.didBecomeActiveNotification] {
                lifecycleObservers.append(center.addObserver(
                    forName: name,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.setAppInBackground(false)
                    }
                })
            }
        }
    }

    deinit {
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Formats `UIApplication.backgroundTimeRemaining` safely without trapping on foreground sentinel values.
    static func formatRemaining(_ seconds: TimeInterval) -> String {
        if seconds.isNaN { return "unknown" }
        if !seconds.isFinite || seconds >= 86_400 { return "unlimited" }
        return String(format: "%.1fs", max(0, seconds))
    }

    /// Starts or deduplicates background execution for an active chat turn (including drafts without a conversation ID).
    func beginTurn(key: String, reason: String = "turn_start") {
        if activeTurnKey == key { return }
        cancelPendingRelease()
        let isFreshTurn = key != lastGrantedTurnKey
        activeTurnKey = key
        if isFreshTurn {
            expiredInCurrentPeriod = false
        }
        reconcile(reason: reason)
    }

    /// Ends the active chat turn. Pass `drain` when a terminal Live Activity / notification publish was just enqueued.
    func endTurn(reason: String = "turn_end", drain: (@MainActor () async -> Void)? = nil) {
        guard activeTurnKey != nil else { return }
        activeTurnKey = nil
        if !hasActiveWork, isEnabled, bgTaskId != .invalid, let drain {
            reconcileAudio()
            scheduleTerminalRelease(reason: reason, drain: drain)
            return
        }
        reconcile(reason: reason)
    }

    /// Updates the count of non-terminal Live Activities tracked by `ActivityCoordinator`.
    func setActivityCount(_ count: Int) {
        let clamped = max(0, count)
        guard clamped != activeActivityCount else { return }
        let becameActive = !hasActiveWork && clamped > 0
        activeActivityCount = clamped
        if becameActive {
            cancelPendingRelease()
            expiredInCurrentPeriod = false
        }
        reconcile(reason: clamped > 0 ? "activity_active" : "activity_idle")
    }

    /// Updates whether Island Lab is actively running a verification session.
    func setLabActive(_ active: Bool) {
        guard active != isLabActive else { return }
        isLabActive = active
        if active {
            cancelPendingRelease()
            expiredInCurrentPeriod = false
        }
        reconcile(reason: active ? "lab_start" : "lab_stop")
    }

    /// Temporarily yield silent audio session while recording or playing TTS.
    /// Never ends or re-requests the UIKit finite background execution task.
    func setAudioSuspended(_ suspended: Bool) {
        guard suspended != suspendedForAudio else { return }
        suspendedForAudio = suspended
        reconcileAudio()
    }

    func setAppInBackground(_ inBackground: Bool) {
        guard inBackground != isAppInBackground else { return }
        isAppInBackground = inBackground
        reconcileAudio()
    }

    func stop(reason: String = "stop") {
        activeTurnKey = nil
        activeActivityCount = 0
        isLabActive = false
        cancelPendingRelease()
        stopAudioIfRunning(deactivateSession: !suspendedForAudio)
        inActivePeriod = false
        expiredInCurrentPeriod = false
        lastGrantedTurnKey = nil
        endBackgroundTaskIfActive(reason: reason)
    }

    private func reconcile(reason: String) {
        if !isEnabled {
            cancelPendingRelease()
            stopAudioIfRunning(deactivateSession: !suspendedForAudio)
            endBackgroundTaskIfActive(reason: reason)
            if !hasActiveWork {
                inActivePeriod = false
                expiredInCurrentPeriod = false
                lastGrantedTurnKey = nil
            }
            return
        }

        if hasActiveWork {
            cancelPendingRelease()
            if !inActivePeriod {
                inActivePeriod = true
                expiredInCurrentPeriod = false
            }
            if bgTaskId == .invalid && !expiredInCurrentPeriod {
                beginBackgroundTask(reason: reason)
            }
            reconcileAudio()
        } else {
            reconcileAudio()
            if !isProtectingTerminalPublish {
                inActivePeriod = false
                expiredInCurrentPeriod = false
                lastGrantedTurnKey = nil
                endBackgroundTaskIfActive(reason: reason)
            }
        }
    }

    private func beginBackgroundTask(reason: String) {
        guard bgTaskId == .invalid else { return }
        nextAssertionToken &+= 1
        let token = nextAssertionToken
        activeAssertionToken = token

        let id = runtime.beginBackgroundTask(withName: "CodegAgentKeepAlive") { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleExpiration(token: token)
                }
            } else {
                DispatchQueue.main.async {
                    Task { @MainActor [weak self] in
                        self?.handleExpiration(token: token)
                    }
                }
            }
        }

        let remaining = Self.formatRemaining(runtime.backgroundTimeRemaining)
        if id == .invalid {
            if activeAssertionToken == token {
                activeAssertionToken = 0
            }
            expiredInCurrentPeriod = true
            log("background", "bgTask denied token=\(token) reason=\(reason) remaining=\(remaining)")
            return
        }

        if activeAssertionToken != token {
            runtime.endBackgroundTask(id)
            return
        }

        bgTaskId = id
        if let activeTurnKey {
            lastGrantedTurnKey = activeTurnKey
        }
        log("background", "bgTask begin token=\(token) reason=\(reason) remaining=\(remaining)")
    }

    private func handleExpiration(token: UInt64) {
        guard activeAssertionToken == token else { return }
        let id = bgTaskId
        bgTaskId = .invalid
        activeAssertionToken = 0
        expiredInCurrentPeriod = true
        cancelPendingRelease()
        let remaining = Self.formatRemaining(runtime.backgroundTimeRemaining)
        log("background", "bgTask expired token=\(token) remaining=\(remaining)")
        if id != .invalid {
            runtime.endBackgroundTask(id)
        }
    }

    private func endBackgroundTaskIfActive(reason: String) {
        guard bgTaskId != .invalid else { return }
        let id = bgTaskId
        let token = activeAssertionToken
        bgTaskId = .invalid
        activeAssertionToken = 0
        let remaining = Self.formatRemaining(runtime.backgroundTimeRemaining)
        log("background", "bgTask end token=\(token) reason=\(reason) remaining=\(remaining)")
        runtime.endBackgroundTask(id)
    }

    private func scheduleTerminalRelease(reason: String, drain: @escaping @MainActor () async -> Void) {
        cancelPendingRelease()
        isProtectingTerminalPublish = true
        releaseGeneration &+= 1
        let gen = releaseGeneration
        let timeoutNs = terminalGraceNanoseconds

        pendingReleaseTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let waiter = Task { @MainActor in
                await drain()
            }
            let timer = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNs)
                guard !Task.isCancelled, let self, self.releaseGeneration == gen else { return }
                waiter.cancel()
                self.finishTerminalRelease(generation: gen, reason: "\(reason)_timeout")
            }
            await waiter.value
            timer.cancel()
            guard !Task.isCancelled, self.releaseGeneration == gen else { return }
            self.finishTerminalRelease(generation: gen, reason: "\(reason)_published")
        }
    }

    private func finishTerminalRelease(generation: UInt64, reason: String) {
        guard releaseGeneration == generation else { return }
        releaseGeneration &+= 1
        pendingReleaseTask = nil
        isProtectingTerminalPublish = false
        guard !hasActiveWork else { return }
        inActivePeriod = false
        expiredInCurrentPeriod = false
        lastGrantedTurnKey = nil
        endBackgroundTaskIfActive(reason: reason)
    }

    private func cancelPendingRelease() {
        if pendingReleaseTask != nil || isProtectingTerminalPublish {
            releaseGeneration &+= 1
            pendingReleaseTask?.cancel()
            pendingReleaseTask = nil
            isProtectingTerminalPublish = false
        }
    }

    private func reconcileAudio() {
        let shouldRunAudio = isEnabled && isAudioKeepAliveEnabled && isAppInBackground && hasActiveWork && !suspendedForAudio
        if shouldRunAudio {
            startAudioIfNeeded()
        } else {
            stopAudioIfRunning(deactivateSession: !suspendedForAudio)
        }
    }

    private func startAudioIfNeeded() {
        guard !isRunning else { return }
        isRunning = true
        log("background", "audioKeepAlive=true activities=\(activeActivityCount) turn=\(activeTurnKey != nil) lab=\(isLabActive)")
        audio.start { [weak self] in
            self?.isRunning = false
        }
    }

    private func stopAudioIfRunning(deactivateSession: Bool) {
        guard isRunning else { return }
        isRunning = false
        log("background", "audioKeepAlive=false suspended=\(suspendedForAudio) deactivate=\(deactivateSession) bg=\(isAppInBackground)")
        audio.stop(deactivateSession: deactivateSession)
    }
}
