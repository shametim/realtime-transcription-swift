import AVFoundation
import Foundation
import os

final class Recorder: @unchecked Sendable {
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.realtimetranscriptionswift", category: "Recorder")
    private var outputContinuation: AsyncStream<AudioBuffer>.Continuation?
    private let audioEngine: AVAudioEngine
    private let transcriber: Transcriber
    private var interruptionTask: Task<Void, Never>?
    private var routeChangeTask: Task<Void, Never>?

    var onInterruptionChanged: (@Sendable (String?) -> Void)?
    var onInterruptionStopRequested: (@Sendable (String) -> Void)?
    var onRouteChangeRecoveryRequested: (@Sendable (String) -> Void)?

    init(transcriber: Transcriber) {
        audioEngine = AVAudioEngine()
        self.transcriber = transcriber
    }

    func record() async throws {
        logger.info("Starting recording session")
        guard await isAuthorized() else {
            logger.error("Microphone authorization denied")
            return
        }
#if os(iOS)
        try setUpAudioSession()
        observeInterruptions()
        observeRouteChanges()
#endif
        try await transcriber.setUpTranscriber()

        for await input in try await audioStream() {
            try await transcriber.streamAudioToTranscriber(input.buffer)
        }

        logger.info("Recording loop exited")
    }

    func stopRecording() async throws {
        logger.info("Stopping recording session")
        interruptionTask?.cancel()
        interruptionTask = nil
        routeChangeTask?.cancel()
        routeChangeTask = nil
        audioEngine.stop()
        outputContinuation?.finish()
        outputContinuation = nil
        try await transcriber.finishTranscribing()
    #if os(iOS)
        try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    #endif
    }

    func pauseRecording() {
        logger.info("Pausing audio engine")
        audioEngine.pause()
    }

    func resumeRecording() throws {
        logger.info("Resuming audio engine")
        try audioEngine.start()
    }

#if os(iOS)
    func setUpAudioSession() throws {
        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(
            .playAndRecord,
            mode: .spokenAudio,
            options: [.allowBluetoothHFP, .defaultToSpeaker]
        )
        try audioSession.setActive(true, options: .notifyOthersOnDeactivation)

        let inputPorts = audioSession.currentRoute.inputs.map(\ .portType.rawValue).joined(separator: ",")
        logger.info("Audio session active with inputs: \(inputPorts, privacy: .public)")
    }

    private func observeInterruptions() {
        guard interruptionTask == nil else { return }

        let audioSession = AVAudioSession.sharedInstance()
        interruptionTask = Task { [weak self] in
            guard let self else { return }

            for await notification in NotificationCenter.default.notifications(
                named: AVAudioSession.interruptionNotification,
                object: audioSession
            ) {
                await self.handleInterruption(notification: notification, audioSession: audioSession)
            }
        }
    }

    private func observeRouteChanges() {
        guard routeChangeTask == nil else { return }

        routeChangeTask = Task { [weak self] in
            guard let self else { return }

            for await notification in NotificationCenter.default.notifications(
                named: AVAudioSession.routeChangeNotification
            ) {
                self.handleRouteChange(notification: notification)
            }
        }
    }

    private func handleInterruption(notification: Notification, audioSession: AVAudioSession) async {
        guard let userInfo = notification.userInfo,
              let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else {
            return
        }

        switch type {
        case .began:
            logger.info("Audio session interruption began")
            pauseRecording()
            let message = "Recording stopped because another audio session interrupted the microphone."
            onInterruptionChanged?(message)
            onInterruptionStopRequested?(message)

        case .ended:
            logger.info("Audio session interruption ended")
            onInterruptionChanged?(nil)

            guard let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt else {
                return
            }

            let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
            guard options.contains(.shouldResume) else {
                return
            }

            do {
                try audioSession.setActive(true)
                try resumeRecording()
            } catch {
                logger.error("Could not resume recording after interruption: \(error.localizedDescription, privacy: .public)")
            }

        @unknown default:
            break
        }
    }

    private func handleRouteChange(notification: Notification) {
        guard let userInfo = notification.userInfo,
              let reasonValue = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else {
            logger.info("Audio route changed with no reason payload")
            return
        }

        let audioSession = AVAudioSession.sharedInstance()
        let inputs = audioSession.currentRoute.inputs.map(\ .portType.rawValue).joined(separator: ",")
        let outputs = audioSession.currentRoute.outputs.map(\ .portType.rawValue).joined(separator: ",")
        logger.info(
            "Audio route change reason=\(String(describing: reason), privacy: .public) inputs=\(inputs, privacy: .public) outputs=\(outputs, privacy: .public) sampleRate=\(audioSession.sampleRate, privacy: .public) bufferDuration=\(audioSession.ioBufferDuration, privacy: .public)"
        )

        switch reason {
        case .newDeviceAvailable, .oldDeviceUnavailable:
            let message = "Audio route changed (\(String(describing: reason))). Rebuilding recorder for the new microphone path."
            onRouteChangeRecoveryRequested?(message)
        default:
            break
        }
    }
#endif

    private func audioStream() async throws -> AsyncStream<AudioBuffer> {
        setupAudioEngine()
        let inputFormat = audioEngine.inputNode.outputFormat(forBus: 0)
        logger.info(
            "Installing tap sampleRate=\(inputFormat.sampleRate, privacy: .public) channels=\(inputFormat.channelCount, privacy: .public)"
        )
        audioEngine.inputNode.installTap(
            onBus: 0,
            bufferSize: 4096,
            format: inputFormat
        ) { [weak self] buffer, _ in
            guard let self else { return }
            self.outputContinuation?.yield(AudioBuffer(buffer: buffer))
        }

        audioEngine.prepare()
        try audioEngine.start()
        logger.info("Audio engine started")

        return AsyncStream(AudioBuffer.self, bufferingPolicy: .unbounded) { continuation in
            outputContinuation = continuation
        }
    }

    private func setupAudioEngine() {
        audioEngine.inputNode.removeTap(onBus: 0)
    }
}
