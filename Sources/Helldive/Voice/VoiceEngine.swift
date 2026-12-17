@preconcurrency import AVFoundation
import CoreAudio
@preconcurrency import CoreML
import FluidAudio
import Foundation

/// Full-duplex, 0%-GPU continuous voice engine running entirely on Apple Neural Engine (ANE):
/// - Smart AEC: enables hardware VoiceProcessingIO on Built-In Mic+Speakers, bypasses it on Bluetooth/USB
///   (preventing AirPods HFP ducking / VoiceProcessingIO CoreAudio hangs) with software self-echo protection
/// - Silero VAD v6 (`FluidAudio.VadManager`, 256 ms streaming chunks on ANE) with 384 ms pre-roll ring buffer
/// - Hesitation-aware smart endpointing (waits longer after filler/conjunction pauses, fires crisply on clean stops)
/// - Parakeet-TDT-0.6B-v3 (`FluidAudio.AsrManager` on ANE, ~60-90 ms transcription, 0% Metal GPU)
/// - Single-flight deduplicated model loading + generation-guarded start/stop lifecycle
/// - Live partial transcripts + instant barge-in `AVSpeechSynthesizer` voice replies
public final class VoiceEngine: NSObject, @unchecked Sendable {
    public enum State: String, Sendable {
        case off
        case loadingModels
        case ready
        case listening
        case transcribing
        case speaking
        case error
    }

    // Callbacks (always dispatched onto MainActor)
    public var onStateChanged: (@MainActor @Sendable (State, String) -> Void)?
    public var onSpeechStarted: (@MainActor @Sendable () -> Void)?
    public var onPartialTranscript: (@MainActor @Sendable (String) -> Void)?
    public var onFinalUtterance: (@MainActor @Sendable (String, Double) -> Void)?

    private static let targetSampleRate: Double = 16_000
    private static let vadChunkSamples: Int = VadManager.chunkSize // 4096 samples = 256 ms @ 16 kHz
    private static let preRollMaxSamples: Int = 6144               // 384 ms @ 16 kHz (never clips first syllable)
    private static let maxUtteranceSamples: Int = 16_000 * 24      // 24 s safety flush

    // Trailing words that usually mean the user is pausing mid-thought rather than finished speaking
    private static let hesitationWords: Set<String> = [
        "and", "or", "but", "so", "to", "the", "a", "an", "in", "on", "at", "for", "of", "with",
        "that", "which", "who", "where", "when", "while", "if", "because", "then", "than",
        "um", "uh", "er", "ah", "hmm", "like", "actually", "basically", "wait", "maybe",
        "could", "can", "would", "should", "just", "also", "into", "from", "about", "my", "your",
    ]

    // Short noise-only artifacts to drop silently
    private static let ignoredFillers: Set<String> = [
        "um", "uh", "hmm", "hm", "mm", "mhm", "ah", "oh", "eh", "er", "you", "yeah", "uh huh",
    ]

    private let stateLock = NSLock()
    private var _isRunning: Bool = false
    private var _isStarting: Bool = false
    private var _lifecycleGen: UInt64 = 0
    private var _isSpeaking: Bool = false
    private var _lastSpokenText: String = ""
    private var _lastSpeechEndedAt: CFAbsoluteTime = 0
    private var _modelsLoaded: Bool = false
    private var _modelLoadTask: Task<(VadManager, AsrManager), Error>?

    private var audioEngine: AVAudioEngine?
    private var configChangeObserver: NSObjectProtocol?
    private var vadManager: VadManager?
    private var asrManager: AsrManager?
    private var processingTask: Task<Void, Never>?
    private var chunkContinuation: AsyncStream<[Float]>.Continuation?

    private let synthesizer = AVSpeechSynthesizer()
    private var preferredVoice: AVSpeechSynthesisVoice?

    public override init() {
        super.init()
        synthesizer.delegate = self
        preferredVoice = Self.selectBestVoice()
    }

    public var isRunning: Bool {
        stateLock.withLock { _isRunning }
    }

    public var isActiveOrStarting: Bool {
        stateLock.withLock { _isRunning || _isStarting }
    }

    public var isSpeaking: Bool {
        stateLock.withLock { _isSpeaking }
    }

    // MARK: - Public Lifecycle (Single-Flight, Generation-Guarded)

    /// Loads Silero VAD + Parakeet-TDT-0.6B-v3 on ANE (deduplicated & off MainActor), requests mic access,
    /// and starts continuous full-duplex listening. Safe to toggle rapidly!
    public func start() async {
        let myGen: UInt64? = stateLock.withLock {
            if _isRunning || _isStarting { return nil }
            _isStarting = true
            _lifecycleGen &+= 1
            return _lifecycleGen
        }
        guard let myGen else { return }

        defer {
            stateLock.withLock {
                if _lifecycleGen == myGen {
                    _isStarting = false
                }
            }
        }

        let granted = await requestMicrophonePermission()
        guard isCurrentGeneration(myGen) else { return }
        guard granted else {
            DiagnosticsLog.log("VOICE_ERROR Microphone permission denied")
            emitState(.error, "Microphone permission denied — enable Helldive in Privacy → Microphone")
            return
        }

        do {
            try await ensureModelsLoaded()
        } catch {
            guard isCurrentGeneration(myGen) else { return }
            DiagnosticsLog.log("VOICE_MODEL_ERROR \(error.localizedDescription)")
            emitState(.error, "Voice model load failed: \(error.localizedDescription)")
            return
        }

        guard isCurrentGeneration(myGen) else {
            DiagnosticsLog.log("VOICE_START_CANCELLED stopped while models were loading")
            return
        }

        do {
            try startAudioPipeline()
            stateLock.withLock {
                if _lifecycleGen == myGen {
                    _isRunning = true
                    _isStarting = false
                }
            }
            DiagnosticsLog.log("VOICE_STARTED continuous ANE Silero VAD + Parakeet-v3 live")
            emitState(.ready, "Voice live — just talk")
        } catch {
            DiagnosticsLog.log("VOICE_AUDIO_ERROR \(error.localizedDescription)")
            emitState(.error, "Audio capture failed: \(error.localizedDescription)")
        }
    }

    public func stop() {
        stopSpeaking()

        stateLock.withLock {
            _lifecycleGen &+= 1
            _isRunning = false
            _isStarting = false
        }

        tearDownAudioPipeline()
        DiagnosticsLog.log("VOICE_STOPPED")
        emitState(.off, "Voice off")
    }

    private func isCurrentGeneration(_ gen: UInt64) -> Bool {
        stateLock.withLock { _lifecycleGen == gen }
    }

    private func tearDownAudioPipeline() {
        if let obs = configChangeObserver {
            NotificationCenter.default.removeObserver(obs)
            configChangeObserver = nil
        }
        processingTask?.cancel()
        processingTask = nil
        chunkContinuation?.finish()
        chunkContinuation = nil

        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            audioEngine = nil
        }
    }

    /// Speaks a short reply asynchronously. Automatically interrupted immediately if the user starts speaking (barge-in).
    public func speak(_ text: String, interruptExisting: Bool = true) {
        let cleaned = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if interruptExisting && self.synthesizer.isSpeaking {
                self.synthesizer.stopSpeaking(at: .immediate)
            }
            let utterance = AVSpeechUtterance(string: cleaned)
            utterance.voice = self.preferredVoice
            utterance.rate = 0.53
            utterance.pitchMultiplier = 1.0
            utterance.volume = 0.92
            utterance.preUtteranceDelay = 0.0
            utterance.postUtteranceDelay = 0.05

            self.stateLock.withLock {
                self._isSpeaking = true
                self._lastSpokenText = cleaned
            }

            DiagnosticsLog.log("VOICE_SPEAK \"\(cleaned.prefix(120))\"")
            self.synthesizer.speak(utterance)
        }
    }

    /// Instant barge-in stop (<10 ms).
    public func stopSpeaking() {
        stateLock.withLock {
            let wasSpeaking = _isSpeaking
            _isSpeaking = false
            if wasSpeaking {
                _lastSpeechEndedAt = CFAbsoluteTimeGetCurrent()
            }
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.synthesizer.isSpeaking || self.synthesizer.isPaused {
                self.synthesizer.stopSpeaking(at: .immediate)
            }
        }
    }

    // MARK: - Permissions & Single-Flight Off-MainActor ANE Model Loading

    private func requestMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { cont in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    cont.resume(returning: granted)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    private func ensureModelsLoaded() async throws {
        let existingTask: Task<(VadManager, AsrManager), Error>? = stateLock.withLock {
            if _modelsLoaded, vadManager != nil, asrManager != nil {
                return nil
            }
            if let existing = _modelLoadTask {
                return existing
            }
            let task = Task.detached(priority: .userInitiated) { () throws -> (VadManager, AsrManager) in
                let t0 = CFAbsoluteTimeGetCurrent()
                let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                let modelsRoot = appSupport.appendingPathComponent("FluidAudio/Models", isDirectory: true)

                // 1. Load Silero VAD v6 directly onto ANE (zero GPU!)
                let vadCfg = VadConfig(defaultThreshold: 0.50, debugMode: false, computeUnits: .cpuAndNeuralEngine)
                let cachedVadFile = modelsRoot
                    .appendingPathComponent("silero-vad", isDirectory: true)
                    .appendingPathComponent(ModelNames.VAD.sileroVadFile)
                let loadedVad: VadManager
                if FileManager.default.fileExists(atPath: cachedVadFile.path) {
                    let mlCfg = MLModelConfiguration()
                    mlCfg.computeUnits = .cpuAndNeuralEngine
                    let mlModel = try MLModel(contentsOf: cachedVadFile, configuration: mlCfg)
                    loadedVad = VadManager(config: vadCfg, vadModel: mlModel)
                    DiagnosticsLog.log("VOICE_VAD loaded from local cache (\(cachedVadFile.lastPathComponent))")
                } else {
                    loadedVad = try await VadManager(config: vadCfg)
                    DiagnosticsLog.log("VOICE_VAD downloaded and loaded")
                }

                // 2. Load Parakeet-TDT-0.6B-v3 directly onto ANE (zero GPU!)
                let cachedAsrDir = modelsRoot.appendingPathComponent("parakeet-tdt-0.6b-v3", isDirectory: true)
                let hasLocalParakeet =
                    FileManager.default.fileExists(atPath: cachedAsrDir.appendingPathComponent("Encoder.mlmodelc").path)
                    && FileManager.default.fileExists(atPath: cachedAsrDir.appendingPathComponent("Decoder.mlmodelc").path)
                    && FileManager.default.fileExists(atPath: cachedAsrDir.appendingPathComponent("JointDecisionv3.mlmodelc").path)
                    && FileManager.default.fileExists(atPath: cachedAsrDir.appendingPathComponent("Preprocessor.mlmodelc").path)
                    && FileManager.default.fileExists(atPath: cachedAsrDir.appendingPathComponent("parakeet_vocab.json").path)

                let asrModels: AsrModels
                if hasLocalParakeet {
                    let mlCfg = MLModelConfiguration()
                    mlCfg.computeUnits = .cpuAndNeuralEngine
                    asrModels = try AsrModels.loadLocal(
                        from: cachedAsrDir,
                        version: .v3,
                        configuration: mlCfg,
                        encoderPrecision: .int8,
                        encoderComputeUnits: .cpuAndNeuralEngine
                    )
                    DiagnosticsLog.log("VOICE_ASR loaded Parakeet-TDT-0.6B-v3 from local cache (ANE)")
                } else {
                    asrModels = try await AsrModels.downloadAndLoad(version: .v3)
                    DiagnosticsLog.log("VOICE_ASR downloaded and loaded Parakeet-TDT-0.6B-v3")
                }

                let loadedAsr = AsrManager(config: .default, models: asrModels)
                _ = TdtDecoderState.make(decoderLayers: asrModels.version.decoderLayers)

                let loadMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
                DiagnosticsLog.log(String(format: "VOICE_MODELS_READY loaded in %.0fms (ANE, 0%% GPU)", loadMs))
                return (loadedVad, loadedAsr)
            }
            _modelLoadTask = task
            return task
        }

        guard let task = existingTask else { return }
        emitState(.loadingModels, "Loading ANE voice models (Silero VAD + Parakeet)…")

        do {
            let (loadedVad, loadedAsr) = try await task.value
            stateLock.withLock {
                self.vadManager = loadedVad
                self.asrManager = loadedAsr
                self._modelsLoaded = true
                self._modelLoadTask = nil
            }
        } catch {
            stateLock.withLock {
                self._modelLoadTask = nil
            }
            throw error
        }
    }

    // MARK: - Full-Duplex AVAudioEngine Capture + Resampling

    /// Only enable Apple's VoiceProcessingIO AEC when both default input and output are Built-In
    /// (MacBook mic + speakers). On Bluetooth (AirPods) or USB mics, VoiceProcessingIO can hang HAL
    /// renegotiation or duck background music (e.g. YouTube Music) to mono telephone quality.
    private static func shouldEnableHardwareVoiceProcessing() -> Bool {
        let inTransport = defaultAudioDeviceTransportType(isInput: true)
        let outTransport = defaultAudioDeviceTransportType(isInput: false)
        return inTransport == kAudioDeviceTransportTypeBuiltIn && outTransport == kAudioDeviceTransportTypeBuiltIn
    }

    private static func defaultAudioDeviceTransportType(isInput: Bool) -> UInt32 {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: isInput ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID)
        guard status == noErr, deviceID != kAudioObjectUnknown else { return 0 }

        var transport: UInt32 = 0
        var tSize = UInt32(MemoryLayout<UInt32>.size)
        var tAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let tStatus = AudioObjectGetPropertyData(deviceID, &tAddr, 0, nil, &tSize, &transport)
        return tStatus == noErr ? transport : 0
    }

    private func startAudioPipeline() throws {
        tearDownAudioPipeline()

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode

        let useHardwareAEC = Self.shouldEnableHardwareVoiceProcessing()
        var aecActive = false
        if useHardwareAEC {
            do {
                try inputNode.setVoiceProcessingEnabled(true)
                aecActive = true
            } catch {
                DiagnosticsLog.log("VOICE_AEC VoiceProcessingIO unavailable (\(error.localizedDescription)) — using software echo guard")
            }
        }

        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            throw NSError(domain: "Helldive.VoiceEngine", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Invalid audio input format (sr=\(hwFormat.sampleRate), ch=\(hwFormat.channelCount))",
            ])
        }

        DiagnosticsLog.log(String(
            format: "VOICE_AUDIO_START sr=%.0f ch=%d hwAEC=%@",
            hwFormat.sampleRate, hwFormat.channelCount, aecActive ? "true" : "false"
        ))

        // Convert to mono at hardware sample rate first (handles 1ch, 2ch, or multi-mic arrays cleanly)
        guard let monoInputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: hwFormat.sampleRate,
            channels: 1,
            interleaved: false
        ),
        let target16kFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: false
        ),
        let converter = AVAudioConverter(from: monoInputFormat, to: target16kFormat) else {
            throw NSError(domain: "Helldive.VoiceEngine", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Could not initialize 16 kHz audio resampler",
            ])
        }

        let (stream, continuation) = AsyncStream<[Float]>.makeStream(bufferingPolicy: .bufferingNewest(64))
        self.chunkContinuation = continuation

        let pendingLock = NSLock()
        var pendingSamples: [Float] = []
        pendingSamples.reserveCapacity(Self.vadChunkSamples * 3)
        let ratio = Self.targetSampleRate / hwFormat.sampleRate
        let chunkSize = Self.vadChunkSamples

        inputNode.installTap(onBus: 0, bufferSize: 2048, format: hwFormat) { buffer, _ in
            let frameCount = Int(buffer.frameLength)
            guard frameCount > 0, let channelData = buffer.floatChannelData else { return }

            let channels = Int(buffer.format.channelCount)
            guard let monoBuf = AVAudioPCMBuffer(pcmFormat: monoInputFormat, frameCapacity: buffer.frameLength) else { return }
            monoBuf.frameLength = buffer.frameLength
            guard let monoDst = monoBuf.floatChannelData?[0] else { return }

            if channels == 1 {
                monoDst.update(from: channelData[0], count: frameCount)
            } else {
                let invCh = 1.0 / Float(channels)
                for i in 0..<frameCount {
                    var sum: Float = 0
                    for c in 0..<channels {
                        sum += channelData[c][i]
                    }
                    monoDst[i] = sum * invCh
                }
            }

            let outCapacity = AVAudioFrameCount(ceil(Double(frameCount) * ratio)) + 32
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: target16kFormat, frameCapacity: outCapacity) else { return }

            var didProvideInput = false
            var convError: NSError?
            let status = converter.convert(to: outBuf, error: &convError) { _, outStatus in
                if didProvideInput {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                didProvideInput = true
                outStatus.pointee = .haveData
                return monoBuf
            }
            guard convError == nil, status != .error, outBuf.frameLength > 0,
                  let outPtr = outBuf.floatChannelData?[0] else { return }

            let nOut = Int(outBuf.frameLength)
            var readyChunks: [[Float]] = []

            pendingLock.lock()
            pendingSamples.append(contentsOf: UnsafeBufferPointer(start: outPtr, count: nOut))
            while pendingSamples.count >= chunkSize {
                readyChunks.append(Array(pendingSamples.prefix(chunkSize)))
                pendingSamples.removeFirst(chunkSize)
            }
            pendingLock.unlock()

            for ch in readyChunks {
                continuation.yield(ch)
            }
        }

        engine.prepare()
        try engine.start()
        self.audioEngine = engine

        // Auto-recover seamlessly if user plugs/unplugs AirPods or switches macOS audio devices mid-session
        self.configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.isRunning else { return }
            DiagnosticsLog.log("VOICE_AUDIO_ROUTE_CHANGED restarting audio tap for new device")
            do {
                try self.startAudioPipeline()
            } catch {
                DiagnosticsLog.log("VOICE_AUDIO_RESTART_ERROR \(error.localizedDescription)")
            }
        }

        self.processingTask = Task.detached(priority: .userInitiated) { [weak self] in
            await self?.runVadAsrLoop(chunkStream: stream)
        }
    }

    // MARK: - Streaming Silero VAD + Hesitation-Aware Endpointing + Parakeet ANE Loop

    private func runVadAsrLoop(chunkStream: AsyncStream<[Float]>) async {
        let models: (VadManager, AsrManager)? = stateLock.withLock {
            guard let v = vadManager, let a = asrManager else { return nil }
            return (v, a)
        }
        guard let (vad, asr) = models else { return }

        var vadState = await vad.makeStreamState()
        let segCfg = VadSegmentationConfig(
            minSpeechDuration: 0.20,
            minSilenceDuration: 0.72,
            maxSpeechDuration: 24.0,
            speechPadding: 0.12,
            negativeThreshold: 0.35
        )

        var preRoll: [Float] = []
        preRoll.reserveCapacity(Self.preRollMaxSamples + Self.vadChunkSamples)

        var isSpeechActive = false
        var utteranceSamples: [Float] = []
        utteranceSamples.reserveCapacity(16_000 * 10)
        var voicedChunkCount = 0
        var consecutiveSilenceChunks = 0
        var chunksSinceLastPartial = 0
        var latestPartial = ""
        var reuseContext = BatchWindowReuseContext()

        for await chunk in chunkStream {
            if Task.isCancelled { break }

            let rms = Self.computeRMS(chunk)
            let speakingNow = self.isSpeaking

            let vadRes: VadStreamResult
            do {
                vadRes = try await vad.processStreamingChunk(chunk, state: vadState, config: segCfg)
                vadState = vadRes.state
            } catch {
                continue
            }

            let prob = vadRes.probability

            // While Helldive itself is speaking, require stronger speech confidence + energy for barge-in
            // so faint speaker bleed won't self-interrupt, while real human speech interrupts immediately!
            let startThreshold: Float = speakingNow ? 0.72 : 0.48
            let minStartRMS: Float = speakingNow ? 0.014 : 0.0045
            let keepAliveThreshold: Float = 0.35

            if !isSpeechActive {
                preRoll.append(contentsOf: chunk)
                if preRoll.count > Self.preRollMaxSamples {
                    preRoll.removeFirst(preRoll.count - Self.preRollMaxSamples)
                }

                if (prob >= startThreshold || vadRes.event?.isStart == true), rms >= minStartRMS {
                    if speakingNow {
                        DiagnosticsLog.log(String(format: "VOICE_BARGE_IN prob=%.2f rms=%.4f", prob, rms))
                        stopSpeaking()
                    }
                    isSpeechActive = true
                    utteranceSamples = preRoll
                    voicedChunkCount = 1
                    consecutiveSilenceChunks = 0
                    chunksSinceLastPartial = 0
                    latestPartial = ""
                    reuseContext = BatchWindowReuseContext()
                    preRoll.removeAll(keepingCapacity: true)

                    emitState(.listening, "Listening…")
                    if let cb = onSpeechStarted {
                        await MainActor.run { cb() }
                    }
                }
            } else {
                utteranceSamples.append(contentsOf: chunk)

                if prob >= keepAliveThreshold && rms >= 0.003 {
                    voicedChunkCount += 1
                    consecutiveSilenceChunks = 0
                } else {
                    consecutiveSilenceChunks += 1
                }

                // Live partial transcription every ~768 ms once >= 0.9s recorded (fast ~50ms on ANE!)
                chunksSinceLastPartial += 1
                if chunksSinceLastPartial >= 3, utteranceSamples.count >= 14_400, consecutiveSilenceChunks < 2 {
                    chunksSinceLastPartial = 0
                    if let partial = await transcribeSamples(utteranceSamples, asr: asr, reuse: reuseContext),
                       !partial.isEmpty, partial != latestPartial {
                        latestPartial = partial
                        if let cb = onPartialTranscript {
                            await MainActor.run { cb(partial) }
                        }
                    }
                }

                // Hesitation-aware dynamic silence budget:
                // - Normal sentence stop: 3 chunks (~768 ms)
                // - Trailing conjunction/filler ("and", "but", "um", "actually", comma): 5 chunks (~1.28 s)
                let endsWithHesitation = Self.looksLikeMidThoughtPause(latestPartial)
                let requiredSilenceChunks = endsWithHesitation ? 5 : 3
                let reachedSilenceEndpoint = consecutiveSilenceChunks >= requiredSilenceChunks
                let reachedMaxDuration = utteranceSamples.count >= Self.maxUtteranceSamples

                if reachedSilenceEndpoint || reachedMaxDuration {
                    let finalSamples = utteranceSamples
                    let hadEnoughVoice = voicedChunkCount >= 2 || finalSamples.count >= 12_288

                    isSpeechActive = false
                    utteranceSamples.removeAll(keepingCapacity: true)
                    voicedChunkCount = 0
                    consecutiveSilenceChunks = 0
                    chunksSinceLastPartial = 0
                    latestPartial = ""
                    vadState = await vad.makeStreamState()

                    guard hadEnoughVoice else {
                        emitState(.ready, "Voice live — just talk")
                        continue
                    }

                    emitState(.transcribing, "Transcribing…")
                    let t0 = CFAbsoluteTimeGetCurrent()
                    let text = await transcribeSamples(finalSamples, asr: asr, reuse: reuseContext) ?? ""
                    let asrMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
                    let cleaned = Self.cleanTranscript(text)

                    if cleaned.isEmpty || isLikelySelfEcho(cleaned) {
                        if !cleaned.isEmpty {
                            DiagnosticsLog.log("VOICE_ECHO_IGNORED \"\(cleaned)\"")
                        }
                        emitState(.ready, "Voice live — just talk")
                        continue
                    }

                    DiagnosticsLog.log(String(
                        format: "VOICE_FINAL (%.0fms ANE, %.1fs audio) \"%@\"",
                        asrMs, Double(finalSamples.count) / Self.targetSampleRate, cleaned
                    ))
                    emitState(.ready, "Heard: “\(cleaned.prefix(48))”")
                    if let cb = onFinalUtterance {
                        await MainActor.run { cb(cleaned, asrMs) }
                    }
                }
            }
        }
    }

    private func transcribeSamples(
        _ samples: [Float],
        asr: AsrManager,
        reuse: BatchWindowReuseContext?
    ) async -> String? {
        guard samples.count >= 6400 else { return nil } // >= 0.4s
        do {
            var decoderState = TdtDecoderState.make(decoderLayers: 2)
            let result = try await asr.transcribe(samples, decoderState: &decoderState, language: .english, reuse: reuse)
            return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            DiagnosticsLog.log("VOICE_ASR_ERR \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Helpers

    private func emitState(_ state: State, _ message: String) {
        guard let cb = onStateChanged else { return }
        Task { @MainActor in
            cb(state, message)
        }
    }

    private static func computeRMS(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sumSq: Float = 0
        for s in samples { sumSq += s * s }
        return sqrt(sumSq / Float(samples.count))
    }

    private static func looksLikeMidThoughtPause(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasSuffix(",") || trimmed.hasSuffix("...") || trimmed.hasSuffix("-") {
            return true
        }
        let words = trimmed
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard let lastWord = words.last else { return false }
        return hesitationWords.contains(lastWord)
    }

    private static func cleanTranscript(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let alphaNum = trimmed.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        guard alphaNum.count >= 2 else { return "" }
        let normalized = trimmed
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if ignoredFillers.contains(normalized) { return "" }
        return trimmed
    }

    /// Extra software echo guard when using external speakers / non-AEC mics.
    private func isLikelySelfEcho(_ transcript: String) -> Bool {
        let (spoken, endedAt, speaking) = stateLock.withLock {
            (_lastSpokenText, _lastSpeechEndedAt, _isSpeaking)
        }

        guard !spoken.isEmpty else { return false }
        let age = CFAbsoluteTimeGetCurrent() - endedAt
        guard speaking || age < 2.2 else { return false }

        let normHeard = transcript.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        let normSpoken = Set(spoken.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty })
        guard !normHeard.isEmpty, !normSpoken.isEmpty else { return false }

        let overlap = normHeard.filter { normSpoken.contains($0) }.count
        let ratio = Double(overlap) / Double(normHeard.count)
        return ratio >= 0.78 && normHeard.count <= normSpoken.count + 2
    }

    private static func selectBestVoice() -> AVSpeechSynthesisVoice? {
        let englishVoices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en-US") || $0.language.hasPrefix("en_US") }
        if let premium = englishVoices.first(where: { $0.quality == .premium }) { return premium }
        if let enhanced = englishVoices.first(where: { $0.quality == .enhanced && ($0.name == "Zoe" || $0.name == "Ava" || $0.name == "Samantha" || $0.name == "Evan") }) {
            return enhanced
        }
        if let anyEnhanced = englishVoices.first(where: { $0.quality == .enhanced }) { return anyEnhanced }
        return AVSpeechSynthesisVoice(language: "en-US")
    }
}

extension VoiceEngine: AVSpeechSynthesizerDelegate {
    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        stateLock.withLock { _isSpeaking = true }
    }

    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        stateLock.withLock {
            _isSpeaking = false
            _lastSpeechEndedAt = CFAbsoluteTimeGetCurrent()
        }
    }

    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        stateLock.withLock {
            _isSpeaking = false
            _lastSpeechEndedAt = CFAbsoluteTimeGetCurrent()
        }
    }
}
