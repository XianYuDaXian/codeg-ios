import SwiftUI
import Foundation
import UIKit

enum DictationPress {
    case began, moved(CGFloat), ended(CGFloat), cancelled
}

@MainActor
final class DictationReview: ObservableObject {
    @Published private(set) var recording: UUID?
    @Published private(set) var displacement: CGFloat = 0
    enum Action: Equatable { case edit, send }
    @Published private(set) var action: Action?
    @Published var canSend = false
    @Published var showOriginal = false
    var cancelling: Bool { displacement >= 72 }

    private var destination: String?

    func begin(_ id: UUID, destination: String? = nil) {
        self.destination = destination
        action = nil
        displacement = 0
        showOriginal = false
        recording = id
    }

    func move(_ distance: CGFloat) {
        let wasCancelling = cancelling
        displacement = min(120, max(0, distance))
        if wasCancelling != cancelling { UISelectionFeedbackGenerator().selectionChanged() }
    }

    func close() {
        destination = nil
        recording = nil
        action = nil
    }

    func handle(_ press: DictationPress, model: AppModel, destination: String,
                sessionId: String?, server: UUID?, prepare: () -> Bool) {
        let voice = model.voiceUI
        switch press {
        case .began:
            guard recording == nil, !voice.isRecording, !voice.isStoppingSpeech, prepare() else { return }
            model.startSpeech(sessionId: sessionId, serverID: server)
            if voice.isRecording { begin(voice.recordingID, destination: destination) }
        case .moved(let y):
            if recording == voice.recordingID { move(y) }
        case .ended(let y):
            guard recording == voice.recordingID else { return }
            move(y)
            if cancelling { dismiss(model) }
            else if voice.isRecording { model.stopSpeech() }
        case .cancelled: dismiss(model)
        }
    }

    func dismiss(_ model: AppModel) {
        guard let id = recording else { return }
        close()
        if id == model.voiceUI.recordingID { model.cancelSpeech() }
    }

    func takeResult(_ voice: VoiceUIState, destination: String, canSend: Bool) -> (action: Action, text: String)? {
        guard let action, let text = readyText(voice) else { return nil }
        defer { close() }
        guard self.destination == destination else { return nil }
        return (action == .send && canSend ? .send : .edit, text)
    }

    func request(_ choice: Action, voice: VoiceUIState) {
        guard action == nil, readyText(voice) != nil, choice != .send || canSend else { return }
        action = choice
    }

    func readyText(_ ui: VoiceUIState) -> String? {
        guard recording == ui.recordingID, !ui.isRecording, !ui.isStoppingSpeech,
              !ui.isPolishingSpeech, ui.speechError == nil else { return nil }
        let text = result(ui)
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    func canTogglePolish(_ ui: VoiceUIState) -> Bool {
        readyText(ui) != nil && ui.polishedSpeechCandidate != nil
    }

    func result(_ ui: VoiceUIState) -> String {
        guard recording == ui.recordingID else { return "" }
        if ui.isRecording || ui.isStoppingSpeech || showOriginal { return ui.speechTranscript }
        return ui.polishedSpeechCandidate ?? ui.speechTranscript
    }
}

struct DictationOverlay: View {
    @ObservedObject var review: DictationReview
    @ObservedObject var voice: VoiceUIState
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var motion: Animation { reduced ? .linear(duration: 0.1) : .spring(duration: 0.32, bounce: 0.12) }
    private var pending: Bool { voice.isStoppingSpeech || voice.isPolishingSpeech }
    private var cancelling: Bool { voice.isRecording && review.cancelling }
    private var hasSwap: Bool { review.canTogglePolish(voice) }
    private var result: String { review.result(voice) }
    private var ready: Bool { review.readyText(voice) != nil }
    private var caption: String {
        if let error = voice.speechError { return error }
        if voice.isRecording {
            if cancelling { return "松开取消" }
            if voice.liveTranscription == false { return "当前服务器仅支持松手后转写 · 上滑取消" }
            return "上滑取消 · 松开结束"
        }
        if voice.isStoppingSpeech { return "正在完成转写…" }
        if voice.isPolishingSpeech { return "正在润色…" }
        if result.isEmpty { return "没听清，请重新录音" }
        if voice.polishFailed { return "润色失败，已保留原文" }
        if hasSwap {
            if review.showOriginal { return "原文" }
            return voice.speechTranscript == voice.polishedSpeechCandidate ? "润色完成，内容未变" : "已润色"
        }
        return "转写完成"
    }
    private var accent: Color { cancelling ? Color(red: 1, green: 0.42, blue: 0.4) : Color(red: 0.32, green: 0.84, blue: 0.59) }
    private func discard() {
        review.dismiss(model)
    }

    var body: some View {
        ZStack {
            if review.recording == voice.recordingID {
                Color.black.opacity(0.9).ignoresSafeArea().transition(.opacity)
                VStack(spacing: 16) {
                    transcript
                    HStack(spacing: 8) {
                        if pending { ProgressView().tint(.white) }
                        Text(caption).font(.callout.weight(.medium)).contentTransition(.opacity)
                        if hasSwap {
                            Button {
                                review.showOriginal.toggle()
                            } label: {
                                Label(review.showOriginal ? "恢复润色" : "撤销润色",
                                      systemImage: review.showOriginal ? "arrow.uturn.forward" : "arrow.uturn.backward")
                                    .font(.callout.weight(.semibold)).padding(.horizontal, 14)
                                    .frame(minHeight: 44).background(accent.opacity(0.14), in: Capsule())
                            }
                            .foregroundStyle(accent).buttonStyle(.plain)
                            .accessibilityIdentifier("dictation.togglePolish")
                        }
                    }
                    .foregroundStyle(cancelling ? accent : .white.opacity(0.8))
                    .multilineTextAlignment(.center).frame(minHeight: 44)
                    if voice.isRecording {
                        waveform
                            .offset(y: reduced ? 0 : -review.displacement * 0.26)
                            .transition(.opacity)
                    } else {
                        reviewActions
                            .transition(reduced ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .frame(maxWidth: 540).padding(.horizontal, 22).padding(.vertical, 24)
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape) { discard() }
                .transition(.opacity)
            }
        }
        .animation(motion, value: review.recording)
        .animation(motion, value: caption)
        .animation(motion, value: review.showOriginal)
        .animation(motion, value: voice.isRecording)
        .onChange(of: voice.recordingID) { _, next in
            if review.recording != next { review.close() }
        }
    }

    private var transcript: some View {
        GeometryReader { viewport in
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 0) {
                        Text(verbatim: result)
                            .font(.title2.weight(.medium)).lineSpacing(6)
                            .foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentTransition(voice.isRecording ? .identity : .opacity)
                            .accessibilityIdentifier("dictation.transcript")
                        Color.clear.frame(height: 1).id("tail")
                    }
                    .frame(minHeight: viewport.size.height, alignment: .center)
                    .background(DisableScrollsToTop())
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: result) { _, _ in
                    if voice.isRecording || voice.isStoppingSpeech {
                        scroll.scrollTo("tail", anchor: .bottom)
                    }
                }
            }
        }
    }

    private var reviewActions: some View {
        HStack(spacing: 10) {
            Button(action: discard) {
                Text("取消").frame(maxWidth: .infinity, minHeight: 54)
                    .background(.white.opacity(0.14), in: Capsule())
            }
            Button { review.request(.edit, voice: voice) } label: {
                Text("编辑").frame(maxWidth: .infinity, minHeight: 54)
                    .background(.white.opacity(0.14), in: Capsule())
            }
            .disabled(!ready).opacity(ready ? 1 : 0.45)
            Button { review.request(.send, voice: voice) } label: {
                Text("发送").frame(maxWidth: .infinity, minHeight: 54)
                    .foregroundStyle(.black).background(accent, in: Capsule())
            }
            .disabled(!ready || !review.canSend).opacity(ready && review.canSend ? 1 : 0.45)
        }
        .font(.headline).foregroundStyle(.white).buttonStyle(CodegButtonStyle())
    }

    private var waveform: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduced)) { tick in
            let time = reduced ? 0 : tick.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<29, id: \.self) { index in
                    let phase = Double(index) * 0.52
                    let envelope = 1 - abs(Double(index - 14)) / 15
                    let amplitude = 6 + envelope * (19 + 13 * sin(time * 8 + phase))
                    Capsule().fill(accent).frame(width: 4, height: CGFloat(amplitude))
                }
            }.frame(height: 56).accessibilityHidden(true)
        }
    }
}
