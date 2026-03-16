import Foundation
import Observation
import SwiftUI
import os

@MainActor
@Observable
final class TranscriptSession {
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.realtimetranscriptionswift", category: "TranscriptSession")
    var isRecording = false
    var isTranscriptComplete = false
    var volatileTranscript: AttributedString = ""
    var finalizedTranscript: AttributedString = ""
    var interruptionMessage: String?
    var lastErrorMessage: String?

    @ObservationIgnored private let pipeline: TranscriptPipeline
    @ObservationIgnored private var eventTask: Task<Void, Never>?

    init() {
        self.pipeline = TranscriptPipeline()
        observePipelineEvents()
    }

    var liveTranscript: AttributedString {
        finalizedTranscript + volatileTranscript
    }

    var displayedTranscript: AttributedString {
        if isRecording {
            return liveTranscript
        }

        return formattedTranscript
    }

    func start() {
        guard !isRecording else { return }
        logger.info("Starting transcript session")

        let shouldStartFresh = !liveTranscript.characters.isEmpty

        if shouldStartFresh {
            resetTranscript()
        }

        lastErrorMessage = nil
        interruptionMessage = nil
        isRecording = true
        isTranscriptComplete = false

        Task { [pipeline] in
            if shouldStartFresh {
                await pipeline.resetTranscript()
            }

            await pipeline.start()
        }
    }

    func stop(markTranscriptComplete: Bool = true) {
        logger.info("Stopping transcript session markTranscriptComplete=\(markTranscriptComplete)")
        guard isRecording else {
            if markTranscriptComplete {
                isTranscriptComplete = !finalizedTranscript.characters.isEmpty
            }
            return
        }

        isRecording = false

        Task { [pipeline] in
            await pipeline.stop(markTranscriptComplete: markTranscriptComplete)
        }
    }

    private func observePipelineEvents() {
        eventTask = Task { [weak self, pipeline] in
            let events = await pipeline.events()

            for await event in events {
                guard let self else { return }
                self.handlePipelineEvent(event)
            }
        }
    }

    private func handlePipelineEvent(_ event: TranscriptPipelineEvent) {
        switch event {
        case .state(let state):
            apply(state: state)

        case .stopped(let markTranscriptComplete):
            logger.info("Received pipeline stop event markTranscriptComplete=\(markTranscriptComplete)")
            if markTranscriptComplete {
                isTranscriptComplete = !finalizedTranscript.characters.isEmpty
            }
        }
    }

    private func apply(state: TranscriptPipelineState) {
        isRecording = state.isRecording
        interruptionMessage = state.interruptionMessage
        lastErrorMessage = state.lastErrorMessage
        finalizedTranscript = AttributedString(state.finalizedTranscript)

        if state.volatileTranscript.isEmpty {
            volatileTranscript = ""
        } else {
            var attributed = AttributedString(state.volatileTranscript)
            attributed.foregroundColor = .purple.opacity(0.4)
            volatileTranscript = attributed
        }
    }

    private func resetTranscript() {
        finalizedTranscript = ""
        volatileTranscript = ""
        isTranscriptComplete = false
    }

    private var formattedTranscript: AttributedString {
        guard isTranscriptComplete else {
            return finalizedTranscript
        }

        var final = AttributedString("")
        var working = AttributedString("")
        let copy = finalizedTranscript

        copy.runs.forEach { run in
            if copy[run.range].characters.contains(".") {
                working.append(copy[run.range])
                final.append(working)
                final.append(AttributedString("\n\n"))
                working = AttributedString("")
            } else if working.characters.isEmpty {
                let newText = copy[run.range].characters
                let attributes = run.attributes
                let trimmed = newText.trimmingPrefix(" ")
                let newAttributed = AttributedString(trimmed, attributes: attributes)
                working.append(newAttributed)
            } else {
                working.append(copy[run.range])
            }
        }

        if final.characters.isEmpty {
            return working
        }

        return final
    }
}