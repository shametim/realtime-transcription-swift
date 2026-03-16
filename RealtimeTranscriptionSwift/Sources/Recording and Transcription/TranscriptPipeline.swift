import Foundation
import os

struct TranscriptPipelineState: Sendable {
    let isRecording: Bool
    let finalizedTranscript: String
    let volatileTranscript: String
    let interruptionMessage: String?
    let lastErrorMessage: String?
}

enum TranscriptPipelineEvent: Sendable {
    case state(TranscriptPipelineState)
    case stopped(markTranscriptComplete: Bool)
}

actor TranscriptPipeline {
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.realtimetranscriptionswift", category: "TranscriptPipeline")

    private var recorder: Recorder?
    private var speechTranscriber: Transcriber?
    private var consumeTask: Task<Void, Never>?
    private var recordTask: Task<Void, Never>?
    private var recorderGeneration = 0

    private var isRecording = false
    private var finalizedTranscript = ""
    private var volatileTranscript = ""
    private var interruptionMessage: String?
    private var lastErrorMessage: String?

    private let eventStream: AsyncStream<TranscriptPipelineEvent>
    private let eventContinuation: AsyncStream<TranscriptPipelineEvent>.Continuation

    init() {
        (eventStream, eventContinuation) = AsyncStream<TranscriptPipelineEvent>.makeStream()
        recorder = nil
        speechTranscriber = nil
        eventContinuation.yield(
            .state(
                TranscriptPipelineState(
                    isRecording: false,
                    finalizedTranscript: "",
                    volatileTranscript: "",
                    interruptionMessage: nil,
                    lastErrorMessage: nil
                )
            )
        )
    }

    func events() -> AsyncStream<TranscriptPipelineEvent> {
        eventStream
    }

    func resetTranscript() {
        finalizedTranscript = ""
        volatileTranscript = ""
        interruptionMessage = nil
        lastErrorMessage = nil
        publishState()
    }

    func start() {
        guard !isRecording else { return }

        if recorder == nil || speechTranscriber == nil {
            configurePipelineComponents()
        }

        logger.info("Starting transcript pipeline")
        lastErrorMessage = nil
        interruptionMessage = nil
        isRecording = true
        publishState()
        startPipelineTasks()
    }

    func stop(markTranscriptComplete: Bool = true) async {
        logger.info("Stopping transcript pipeline markTranscriptComplete=\(markTranscriptComplete)")
        guard isRecording || recordTask != nil else {
            eventContinuation.yield(.stopped(markTranscriptComplete: markTranscriptComplete))
            return
        }

        isRecording = false
        publishState()
        await stopCurrentPipeline(markTranscriptComplete: markTranscriptComplete)
    }

    private func configureRecorderCallbacks() {
        guard let recorder else { return }

        let generation = recorderGeneration
        recorder.onInterruptionChanged = { [weak self] message in
            guard let self else { return }

            Task {
                await self.handleInterruptionMessageChange(message, generation: generation)
            }
        }

        recorder.onInterruptionStopRequested = { [weak self] message in
            guard let self else { return }

            Task {
                await self.handleInterruptionStop(message: message, generation: generation)
            }
        }

        recorder.onRouteChangeRecoveryRequested = { [weak self] message in
            guard let self else { return }

            Task {
                await self.recoverFromRouteChange(message: message, generation: generation)
            }
        }
    }

    private func configurePipelineComponents() {
        let transcriber = Transcriber()
        let recorder = Recorder(transcriber: transcriber)
        speechTranscriber = transcriber
        self.recorder = recorder
        configureRecorderCallbacks()
    }

    private func rebuildPipeline() {
        recorderGeneration += 1
        configurePipelineComponents()
    }

    private func startPipelineTasks() {
        consumeTask?.cancel()
        let generation = recorderGeneration
        consumeTask = Task { [weak self] in
            guard let self else { return }
            await self.consumeTranscript(generation: generation)
        }

        recordTask?.cancel()
        recordTask = Task { [weak self] in
            guard let self else { return }
            await self.runRecorder(generation: generation)
        }
    }

    private func consumeTranscript(generation: Int) async {
        guard generation == recorderGeneration else { return }
        guard let speechTranscriber else { return }

        for await chunk in speechTranscriber.transcriptStream {
            guard generation == recorderGeneration else { return }
            apply(chunk: chunk)
        }

        guard generation == recorderGeneration else { return }
        logger.info("Transcript stream consumer exited")
    }

    private func runRecorder(generation: Int) async {
        guard generation == recorderGeneration else { return }
        guard let recorder else { return }

        do {
            try await recorder.record()
        } catch {
            handleRecordingError(error, generation: generation)
        }
    }

    private func stopCurrentPipeline(markTranscriptComplete: Bool) async {
        let generation = recorderGeneration
        guard let recorder else {
            finishStopping(markTranscriptComplete: markTranscriptComplete)
            rebuildPipeline()
            return
        }

        let activeRecordTask = recordTask
        let activeConsumeTask = consumeTask

        do {
            try await recorder.stopRecording()
        } catch {
            handleRecordingError(error, generation: generation)
            return
        }

        await activeRecordTask?.value
        await activeConsumeTask?.value
        promoteVolatileTranscriptIfNeeded(reason: "stop")
        finishStopping(markTranscriptComplete: markTranscriptComplete)
        rebuildPipeline()
    }

    private func apply(chunk: TranscriptChunk) {
        if chunk.isFinal {
            finalizedTranscript += chunk.text
            volatileTranscript = ""
            logger.info("Final transcript chunk: \(chunk.text, privacy: .public)")
            publishState()
            return
        }

        volatileTranscript = chunk.text
        publishState()
    }

    private func handleInterruptionMessageChange(_ message: String?, generation: Int) {
        guard generation == recorderGeneration else { return }

        logger.info("Interruption message updated: \(message ?? "nil", privacy: .public)")
        interruptionMessage = message
        publishState()
    }

    private func recoverFromRouteChange(message: String, generation: Int) async {
        guard isRecording, generation == recorderGeneration else { return }

        logger.info("Recovering from route change: \(message, privacy: .public)")
        interruptionMessage = message
        publishState()

        let activeRecordTask = recordTask
        let activeConsumeTask = consumeTask
        guard let recorder else { return }

        do {
            try await recorder.stopRecording()
        } catch {
            handleRecordingError(error, generation: generation)
            return
        }

        await activeRecordTask?.value
        await activeConsumeTask?.value

        consumeTask = nil
        recordTask = nil
        promoteVolatileTranscriptIfNeeded(reason: "route-change")
        rebuildPipeline()
        startPipelineTasks()
        interruptionMessage = nil
        publishState()
    }

    private func handleInterruptionStop(message: String, generation: Int) async {
        guard isRecording, generation == recorderGeneration else { return }

        logger.info("Stopping due to interruption: \(message, privacy: .public)")
        interruptionMessage = message
        isRecording = false
        publishState()

        let activeRecordTask = recordTask
        let activeConsumeTask = consumeTask
        guard let recorder else { return }

        do {
            try await recorder.stopRecording()
        } catch {
            handleRecordingError(error, generation: generation)
            return
        }

        await activeRecordTask?.value
        await activeConsumeTask?.value
        promoteVolatileTranscriptIfNeeded(reason: "interruption")
        finishStopping(markTranscriptComplete: false, clearInterruptionMessage: false)
        rebuildPipeline()
    }

    private func promoteVolatileTranscriptIfNeeded(reason: String) {
        guard !volatileTranscript.isEmpty else { return }

        finalizedTranscript += volatileTranscript
        volatileTranscript = ""
        logger.info("Promoted volatile transcript to final due to \(reason, privacy: .public)")
        publishState()
    }

    private func finishStopping(markTranscriptComplete: Bool, clearInterruptionMessage: Bool = true) {
        logger.info("Finishing transcript pipeline stop markTranscriptComplete=\(markTranscriptComplete)")
        consumeTask = nil
        recordTask = nil

        if clearInterruptionMessage {
            interruptionMessage = nil
        }

        eventContinuation.yield(.stopped(markTranscriptComplete: markTranscriptComplete))
    }

    private func handleRecordingError(_ error: Error, generation: Int) {
        guard generation == recorderGeneration else {
            logger.info("Ignoring error from stale recorder: \(error.localizedDescription, privacy: .public)")
            return
        }

        logger.error("Transcript pipeline error: \(error.localizedDescription, privacy: .public)")
        lastErrorMessage = error.localizedDescription
        isRecording = false
        consumeTask?.cancel()
        consumeTask = nil
        recordTask?.cancel()
        recordTask = nil
        interruptionMessage = nil
        publishState()
        rebuildPipeline()
    }

    private func publishState() {
        eventContinuation.yield(.state(currentState))
    }

    private var currentState: TranscriptPipelineState {
        TranscriptPipelineState(
            isRecording: isRecording,
            finalizedTranscript: finalizedTranscript,
            volatileTranscript: volatileTranscript,
            interruptionMessage: interruptionMessage,
            lastErrorMessage: lastErrorMessage
        )
    }
}