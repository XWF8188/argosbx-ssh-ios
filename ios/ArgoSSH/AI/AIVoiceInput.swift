import Foundation
import Combine
import Speech
import AVFoundation

// MARK: - 语音输入纯逻辑（状态机 + 文本合并，可单测）

enum AIVoiceState: Equatable {
    case idle
    case requestingPermission
    case recording
    case stopping
    case denied
    case unavailable
}

enum AIVoiceEvent: Equatable {
    case tapMic
    case permissionGranted
    case permissionDenied
    case recognizerUnavailable
    case finished
    case failed
}

enum AIVoiceLogic {
    /// 状态机：录音中再点麦克风=停止；权限拒绝/不可用回到可重试的终态（再点重新申请/检查）。
    static func nextState(_ state: AIVoiceState, _ event: AIVoiceEvent) -> AIVoiceState {
        switch (state, event) {
        case (.idle, .tapMic), (.denied, .tapMic), (.unavailable, .tapMic):
            return .requestingPermission
        case (.requestingPermission, .permissionGranted):
            return .recording
        case (.requestingPermission, .permissionDenied):
            return .denied
        case (.requestingPermission, .recognizerUnavailable),
             (.idle, .recognizerUnavailable):
            return .unavailable
        case (.recording, .tapMic):
            return .stopping
        case (.stopping, .finished), (.recording, .finished),
             (.stopping, .failed), (.recording, .failed),
             (.requestingPermission, .failed):
            return .idle
        default:
            return state
        }
    }

    /// 听写结果填入输入框：接在原有文字后面（不覆盖），可继续编辑，不自动发送。
    static func mergedInput(base: String, transcript: String) -> String {
        let heard = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !heard.isEmpty else { return base }
        guard !base.isEmpty else { return heard }
        if base.hasSuffix(" ") || base.hasSuffix("\n") { return base + heard }
        return base + " " + heard
    }

    static let deniedMessage =
        "麦克风或语音识别权限被拒绝，听写用不了。去「设置 → ArgoSSH」打开麦克风和语音识别，再回来点麦克风。"
    static let unavailableMessage =
        "这台设备当前不能用中文语音识别（识别服务不可用或不支持 zh-CN），先打字输入吧。"
}

// MARK: - 语音输入控制器（Speech 中文听写，实时填入输入框）

@MainActor
final class AIVoiceInputController: ObservableObject {
    @Published private(set) var state: AIVoiceState = .idle
    /// 权限拒绝/不可用的人话提示（View 弹窗，带「去设置」）
    @Published var alertMessage: String?

    var isRecording: Bool { state == .recording || state == .requestingPermission }

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var baseText = ""
    private var onText: ((String) -> Void)?

    /// 点麦克风：空闲→申请权限开始听写；录音中→停止（文字留在输入框可编辑，不自动发送）。
    func toggle(currentInput: String, onText: @escaping (String) -> Void) {
        switch state {
        case .recording, .requestingPermission:
            stop()
        case .idle, .denied, .unavailable:
            baseText = currentInput
            self.onText = onText
            start()
        case .stopping:
            break
        }
    }

    private func start() {
        guard let recognizer, recognizer.isAvailable else {
            state = AIVoiceLogic.nextState(state, .tapMic)
            state = AIVoiceLogic.nextState(state, .recognizerUnavailable)
            alertMessage = AIVoiceLogic.unavailableMessage
            return
        }
        state = AIVoiceLogic.nextState(state, .tapMic)
        SFSpeechRecognizer.requestAuthorization { [weak self] speechStatus in
            AVAudioApplication.requestRecordPermission { micGranted in
                Task { @MainActor in
                    guard let self else { return }
                    if self.cancelledWhileRequesting {
                        self.cancelledWhileRequesting = false
                        return
                    }
                    guard speechStatus == .authorized, micGranted else {
                        self.state = AIVoiceLogic.nextState(self.state, .permissionDenied)
                        self.alertMessage = AIVoiceLogic.deniedMessage
                        return
                    }
                    self.state = AIVoiceLogic.nextState(self.state, .permissionGranted)
                    self.beginRecording(with: recognizer)
                }
            }
        }
    }

    private func beginRecording(with recognizer: SFSpeechRecognizer) {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default,
                                    options: [.duckOthers, .defaultToSpeaker])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            fail("音频会话启动失败：\(error.localizedDescription)")
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        recognitionRequest = request

        let engine = AVAudioEngine()
        audioEngine = engine
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            cleanup()
            fail("录音启动失败：\(error.localizedDescription)")
            return
        }

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                if let result {
                    let heard = result.bestTranscription.formattedString
                    self.onText?(AIVoiceLogic.mergedInput(base: self.baseText,
                                                          transcript: heard))
                    if result.isFinal {
                        self.finish()
                    }
                }
                if let error, self.state == .recording {
                    // 用户主动停止也会带错误进来，那时 state 已不是 recording，不弹窗
                    self.cleanup()
                    self.state = AIVoiceLogic.nextState(self.state, .failed)
                    self.alertMessage = "听写中断了：\(error.localizedDescription)。已识别的文字保留在输入框里。"
                }
            }
        }
    }

    private func stop() {
        if state == .requestingPermission {
            // 还在等权限弹窗：标记取消，迟到的授权回调不再开始录音
            cancelledWhileRequesting = true
            state = .idle
            return
        }
        state = AIVoiceLogic.nextState(state, .tapMic)   // recording -> stopping
        cleanup()
        state = AIVoiceLogic.nextState(state, .finished)
    }

    private var cancelledWhileRequesting = false

    private func finish() {
        cleanup()
        state = AIVoiceLogic.nextState(state, .finished)
    }

    private func fail(_ message: String) {
        cleanup()
        state = AIVoiceLogic.nextState(state, .failed)
        alertMessage = message
    }

    private func cleanup() {
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        if let engine = audioEngine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        audioEngine = nil
        try? AVAudioSession.sharedInstance().setActive(
            false, options: .notifyOthersOnDeactivation)
    }
}
