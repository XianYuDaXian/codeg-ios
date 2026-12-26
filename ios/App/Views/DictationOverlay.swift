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
    @Published private(set) var edit: UUID?
    @Published var showOriginal = false
    var cancelling: Bool { displacement >= 72 }

    func begin(_ id: UUID) {
        displacement = 0
        showOriginal = false
        recording = id
    }

    func move(_ distance: CGFloat) {
        let wasCancelling = cancelling
        displacement = min(120, max(0, distance))
        if wasCancelling != cancelling { UISelectionFeedbackGenerator().selectionChanged() }
    }

    func close() { recording = nil }
    func requestEdit() { edit = UUID() }
    func result(_ ui: VoiceUIState) -> String {
        showOriginal ? ui.speechTranscript : ui.polishedSpeechCandidate ?? ui.speechTranscript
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
    private var hasSwap: Bool { voice.polishedSpeechCandidate != nil && !pending }
    private var result: String { review.result(voice) }
    private var caption: String {
        if let error = voice.speechError { return error }
        if voice.isRecording { return cancelling ? "松开取消" : "上滑取消 · 松开停录" }
        if voice.isStoppingSpeech { return "正在完成转写…" }
        if voice.isPolishingSpeech { return "正在润色…" }
        if result.isEmpty { return "没听清，请重新录音" }
        if hasSwap { return review.showOriginal ? "原文" : "已润色" }
        return "转写完成"
    }
    private var accent: Color { cancelling ? Color(red: 1, green: 0.42, blue: 0.4) : Color(red: 0.32, green: 0.84, blue: 0.59) }
    private func discard() {
        guard review.recording == voice.recordingID else { return }
        review.close()
        model.cancelSpeech()
    }

    var body: some View {
        ZStack {
            if review.recording == voice.recordingID {
                Color.black.opacity(0.83).ignoresSafeArea().transition(.opacity)
                VStack(spacing: 20) {
                    Spacer(minLength: 20)
                    if !result.isEmpty {
                        ScrollView {
                            Text(verbatim: result)
                                .font(.title3.weight(.medium)).lineSpacing(4)
                                .foregroundStyle(.black).frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .contentTransition(.opacity)
                                .background(DisableScrollsToTop())
                        }
                        .defaultScrollAnchor(.bottom)
                        .frame(maxHeight: 230)
                        .padding(22)
                        .background(accent, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                        .transition(reduced ? .opacity : .scale(scale: 0.93).combined(with: .opacity))
                    }
                    HStack {
                        if pending { ProgressView().tint(.white) }
                        Text(caption).font(.callout.weight(.medium)).contentTransition(.opacity)
                    }
                    .foregroundStyle(.white).multilineTextAlignment(.center)
                    Spacer(minLength: 8)
                    if voice.isRecording {
                        waveform
                            .offset(y: reduced ? 0 : -review.displacement * 0.26)
                            .transition(.opacity)
                    } else {
                        HStack(spacing: 12) {
                            Button {
                                if hasSwap { review.showOriginal.toggle() } else { discard() }
                            } label: {
                                Text(hasSwap ? (review.showOriginal ? "恢复润色" : "撤销润色") : "取消")
                                    .contentTransition(.opacity).frame(maxWidth: .infinity, minHeight: 56)
                                    .background(.white.opacity(0.15), in: Capsule())
                            }
                            Button { review.requestEdit() } label: {
                                Label("编辑", systemImage: "pencil").frame(maxWidth: .infinity, minHeight: 56)
                                    .foregroundStyle(.black).background(accent, in: Capsule())
                            }
                            .disabled(pending || result.isEmpty || voice.speechError != nil)
                            .opacity(pending || result.isEmpty || voice.speechError != nil ? 0.4 : 1)
                        }
                        .foregroundStyle(.white).font(.headline).buttonStyle(CodegButtonStyle())
                        .transition(reduced ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .frame(maxWidth: 540).padding(.horizontal, 24).padding(.bottom, 30)
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape) { discard() }
                .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { drag in
                    if !voice.isRecording && drag.translation.height > 100 && drag.startLocation.y > 350 { discard() }
                })
                .transition(.opacity)
            }
        }
        .animation(motion, value: review.recording)
        .animation(motion, value: caption)
        .animation(motion, value: result)
        .animation(motion, value: voice.isRecording)
        .onChange(of: voice.recordingID) { _, next in
            if review.recording != next { review.close() }
        }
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
