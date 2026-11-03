import Foundation
import Speech
import AVFoundation

/// 语音识别(中文):按下开始,松开结束,返回识别文本。
/// 需要 NSSpeechRecognitionUsageDescription 与 NSMicrophoneUsageDescription。
@MainActor
final class SpeechService: NSObject, ObservableObject, SFSpeechRecognizerDelegate, AVSpeechSynthesizerDelegate {
    @Published var isRecording = false
    @Published var transcript = ""
    @Published var errorMessage: String?

    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var startTask: Task<Void, Never>?
    private var task: SFSpeechRecognitionTask?
    private let engine = AVAudioEngine()

    func toggleRecording(onFinal: @escaping @MainActor (String) -> Void) {
        if isRecording {
            stop()
        } else {
            startTask?.cancel()
            startTask = Task { await start(onFinal: onFinal) }
        }
    }

    func start(onFinal: @escaping @MainActor (String) -> Void) async {
        errorMessage = nil
        transcript = ""
        let hasPermission = await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status == .authorized)
            }
        }
        guard !Task.isCancelled else { return }
        guard hasPermission else {
            errorMessage = "未获得语音识别权限,请在系统设置中开启"
            return
        }
        let micGranted = await withCheckedContinuation { cont in
            AVAudioApplication.requestRecordPermission { granted in
                cont.resume(returning: granted)
            }
        }
        guard !Task.isCancelled else { return }
        guard micGranted else {
            errorMessage = "未获得麦克风权限,请在系统设置中开启"
            return
        }

        recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
        guard recognizer?.isAvailable == true else {
            errorMessage = "语音识别暂不可用"
            return
        }
        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.record, mode: .measurement, options: .duckOthers)
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)

            request = SFSpeechAudioBufferRecognitionRequest()
            request?.shouldReportPartialResults = true

            task = request?.shouldReportPartialResults == true
                ? recognizer?.recognitionTask(with: request!, resultHandler: { [weak self] result, error in
                    Task { @MainActor in
                        if let result {
                            self?.transcript = result.bestTranscription.formattedString
                        }
                        if error != nil || result?.isFinal == true {
                            self?.finishRecording(onFinal: onFinal)
                        }
                    }
                })
                : nil

            let inputNode = engine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                self?.request?.append(buffer)
            }
            engine.prepare()
            try engine.start()
            isRecording = true
        } catch {
            errorMessage = "无法启动麦克风:\(error.localizedDescription)"
        }
    }

    func stop() {
        startTask?.cancel(); startTask = nil
        finishRecording(onFinal: nil)
    }

    private func finishRecording(onFinal: (@MainActor (String) -> Void)?) {
        guard isRecording else { return }
        isRecording = false
        request?.endAudio()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        task?.cancel()
        task = nil
        request = nil
        if !text.isEmpty {
            onFinal?(text)
        }
    }
}
