import Foundation
import AVFoundation
import Speech
import os

private let log = Logger(subsystem: "com.alikhundmiri.slydeback", category: "voice")

/// Records the microphone and transcribes it on this iPhone, live. `text` is everything heard
/// so far: finalized words plus the current guess.
///
/// Prefers SpeechAnalyzer (iOS 26), whose language model is a one-time download. Until that
/// download is done, falls back to SFSpeechRecognizer's on-device mode, so the first tap
/// never waits on a download. Audio never leaves the phone in either path.
@MainActor
@Observable
final class VoiceCapture {
    enum CaptureError: LocalizedError {
        case micDenied
        case speechDenied
        case unsupportedLanguage
        case noAudioFormat

        var errorDescription: String? {
            switch self {
            case .micDenied: "SlydeBack can't hear you. Turn on the microphone in Settings, or type instead."
            case .speechDenied: "Speech recognition is off for SlydeBack. Turn it on in Settings, or type instead."
            case .unsupportedLanguage: "Voice isn't ready on this device yet. Paste or type instead."
            case .noAudioFormat: "Couldn't start the microphone. Try again, or type instead."
            }
        }
    }

    private(set) var finalized = ""
    private(set) var volatile = ""
    private(set) var isRecording = false
    private(set) var isPreparing = false
    /// 0...1, for the button's pulse.
    private(set) var level: Float = 0

    var text: String {
        [finalized, volatile].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private let engine = AVAudioEngine()

    // SpeechAnalyzer path
    private var analyzerLocale: Locale?
    private var preparing: Task<Locale, Error>?
    private var analyzer: SpeechAnalyzer?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?

    // SFSpeechRecognizer fallback
    private var legacyRequest: SFSpeechAudioBufferRecognitionRequest?
    private var legacyTask: SFSpeechRecognitionTask?

    // MARK: Prepare

    /// Starts the one-time SpeechAnalyzer model download in the background. Call when the
    /// screen opens. Recording works before it finishes, through the fallback.
    func prepare() {
        guard analyzerLocale == nil, preparing == nil else { return }
        let task = Task { () throws -> Locale in
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: .current) else {
                throw CaptureError.unsupportedLanguage
            }
            let probe = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
            // An app must reserve a locale before it can download or use its model.
            if !(await AssetInventory.reservedLocales).contains(where: { $0.identifier == locale.identifier }) {
                try await AssetInventory.reserve(locale: locale)
            }
            if let install = try await AssetInventory.assetInstallationRequest(supporting: [probe]) {
                log.notice("speech model for \(locale.identifier) downloading")
                try await install.downloadAndInstall()
            }
            log.notice("speech model for \(locale.identifier) ready")
            return locale
        }
        preparing = task
        Task {
            do {
                analyzerLocale = try await task.value
            } catch {
                log.error("speech model unavailable: \(error.localizedDescription)")
            }
            preparing = nil
        }
    }

    // MARK: Record

    /// Keeps whatever was said before, so the user can talk in several bursts.
    func start() async throws {
        guard !isRecording, !isPreparing else { return }
        isPreparing = true
        defer { isPreparing = false }

        guard await AVAudioApplication.requestRecordPermission() else { throw CaptureError.micDenied }

        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        #endif

        if let locale = analyzerLocale {
            try await startAnalyzer(locale: locale)
        } else {
            prepare()
            try await startLegacy()
        }
        isRecording = true
    }

    private func startAnalyzer(locale: Locale) async throws {
        log.notice("recording with SpeechAnalyzer")
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw CaptureError.noAudioFormat
        }
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        inputContinuation = continuation
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer

        resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    let piece = String(result.text.characters).trimmingCharacters(in: .whitespaces)
                    guard let self else { return }
                    if result.isFinal {
                        self.append(piece)
                        self.volatile = ""
                    } else {
                        self.volatile = piece
                    }
                }
            } catch {
                // Results end with the analyzer; nothing to report.
            }
        }

        Self.installAnalyzerTap(on: engine.inputNode, to: format, feeding: continuation, level: levelSink)
        engine.prepare()
        try engine.start()
        try await analyzer.start(inputSequence: stream)
    }

    private func startLegacy() async throws {
        log.notice("recording with SFSpeechRecognizer (on-device)")
        guard await Self.requestSpeechAuthorization() else { throw CaptureError.speechDenied }
        guard let recognizer = SFSpeechRecognizer(locale: .current) ?? SFSpeechRecognizer(),
              recognizer.supportsOnDeviceRecognition else {
            throw CaptureError.unsupportedLanguage
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true   // never send audio to a server
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        legacyRequest = request

        // The legacy transcript is cumulative for the whole recording, so it lives in `volatile`
        // until stop() folds it into `finalized`.
        legacyTask = Self.recognize(with: recognizer, request: request) { [weak self] text in
            Task { @MainActor [weak self] in self?.volatile = text }
        }
        Self.installLegacyTap(on: engine.inputNode, feeding: request, level: levelSink)
        engine.prepare()
        try engine.start()
    }

    func stop() async {
        guard isRecording else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()

        if let analyzer {
            inputContinuation?.finish()
            inputContinuation = nil
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
            await resultsTask?.value
            resultsTask = nil
            self.analyzer = nil
        }
        if let legacyRequest {
            legacyRequest.endAudio()
            // Give the recognizer a moment to deliver its last words.
            try? await Task.sleep(for: .milliseconds(600))
            legacyTask?.finish()
            legacyTask = nil
            self.legacyRequest = nil
        }

        isRecording = false
        level = 0
        append(volatile)
        volatile = ""
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    func reset() {
        finalized = ""
        volatile = ""
    }

    private func append(_ piece: String) {
        let piece = piece.trimmingCharacters(in: .whitespaces)
        guard !piece.isEmpty else { return }
        finalized = finalized.isEmpty ? piece : finalized + " " + piece
    }

    private var levelSink: @Sendable (Float) -> Void {
        { [weak self] level in Task { @MainActor [weak self] in self?.level = level } }
    }

    // MARK: Off the main actor
    //
    // These are nonisolated so their closures aren't MainActor-isolated: AVAudioEngine and
    // SFSpeechRecognizer call them on background threads, where a MainActor closure would trap.

    nonisolated private static func installAnalyzerTap(
        on input: AVAudioInputNode,
        to format: AVAudioFormat,
        feeding continuation: AsyncStream<AnalyzerInput>.Continuation,
        level: @escaping @Sendable (Float) -> Void
    ) {
        let micFormat = input.outputFormat(forBus: 0)
        nonisolated(unsafe) let converter = AVAudioConverter(from: micFormat, to: format)
        input.installTap(onBus: 0, bufferSize: 4096, format: micFormat) { buffer, _ in
            level(rms(buffer))
            continuation.yield(AnalyzerInput(buffer: convert(buffer, with: converter, to: format) ?? buffer))
        }
    }

    nonisolated private static func installLegacyTap(
        on input: AVAudioInputNode,
        feeding request: SFSpeechAudioBufferRecognitionRequest,
        level: @escaping @Sendable (Float) -> Void
    ) {
        nonisolated(unsafe) let request = request
        input.installTap(onBus: 0, bufferSize: 4096, format: input.outputFormat(forBus: 0)) { buffer, _ in
            level(rms(buffer))
            request.append(buffer)
        }
    }

    nonisolated private static func recognize(
        with recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        onText: @escaping @Sendable (String) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            if let result { onText(result.bestTranscription.formattedString) }
            if let error { log.notice("recognizer ended: \(error.localizedDescription)") }
        }
    }

    nonisolated private static func requestSpeechAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
    }

    nonisolated private static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter?, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let converter, buffer.format != format else { return buffer }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil ? out : nil
    }

    nonisolated private static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += data[i] * data[i] }
        let rms = (sum / Float(buffer.frameLength)).squareRoot()
        return min(1, rms * 12)
    }
}
