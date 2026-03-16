import AVFoundation
import Foundation
import Speech

final class Transcriber {
    private var inputSequence: AsyncStream<AnalyzerInput>?
    private var inputBuilder: AsyncStream<AnalyzerInput>.Continuation?
    private var transcriber: SpeechTranscriber?
    private var analyzer: SpeechAnalyzer?
    private var recognizerTask: Task<Void, Error>?

    var analyzerFormat: AVAudioFormat?
    var converter = BufferConverter()

    let transcriptStream: AsyncStream<TranscriptChunk>
    private let transcriptContinuation: AsyncStream<TranscriptChunk>.Continuation

    init() {
        (transcriptStream, transcriptContinuation) = AsyncStream<TranscriptChunk>.makeStream()
    }

    func prewarmAnalyzer() async throws {
        _ = try configureModulesIfNeeded()

        do {
            analyzerFormat = try await SpeechTranscriberInitializer.shared.initializeIfNeeded(locale: Locale.current)
        } catch let error as TranscriptionError {
            print(error.descriptionString)
            return
        }
    }

    func setUpTranscriber() async throws {
        try await prewarmAnalyzer()

        guard recognizerTask == nil else {
            return
        }

        guard let transcriber, let analyzer else {
            throw TranscriptionError.failedToSetupRecognitionStream
        }

        (inputSequence, inputBuilder) = AsyncStream<AnalyzerInput>.makeStream()

        guard let inputSequence else { return }
        let results = transcriber.results
        let transcriptContinuation = transcriptContinuation

        recognizerTask = Task {
            do {
                for try await result in results {
                    let text = result.text.characters.map(String.init).joined()
                    if result.isFinal {
                        transcriptContinuation.yield(TranscriptChunk(text: text, isFinal: true))
                    } else {
                        transcriptContinuation.yield(TranscriptChunk(text: text, isFinal: false))
                    }
                }
            } catch {
                print("speech recognition failed")
            }
        }

        try await analyzer.start(inputSequence: inputSequence)
    }

    func streamAudioToTranscriber(_ buffer: AVAudioPCMBuffer) async throws {
        guard let inputBuilder, let analyzerFormat else {
            throw TranscriptionError.invalidAudioDataType
        }

        let converted = try converter.convertBuffer(buffer, to: analyzerFormat)
        let input = AnalyzerInput(buffer: converted)
        inputBuilder.yield(input)
    }

    func finishTranscribing() async throws {
        inputBuilder?.finish()
        try await analyzer?.finalizeAndFinishThroughEndOfInput()
        recognizerTask?.cancel()
        recognizerTask = nil
        inputSequence = nil
        inputBuilder = nil
        transcriptContinuation.finish()
        analyzer = nil
        transcriber = nil
    }
}

extension Transcriber {
    private func configureModulesIfNeeded() throws -> SpeechTranscriber {
        if let transcriber {
            if analyzer == nil {
                analyzer = SpeechAnalyzer(modules: [transcriber, SpeechDetector()])
            }

            return transcriber
        }

        let preset = SpeechTranscriber.Preset.progressiveTranscription
        let transcriber = SpeechTranscriber(
            locale: Locale.current,
            transcriptionOptions: [],
            reportingOptions: preset.reportingOptions,
            attributeOptions: preset.attributeOptions
        )

        self.transcriber = transcriber
        analyzer = SpeechAnalyzer(modules: [transcriber, SpeechDetector()])
        return transcriber
    }

    func releaseLocales() async {
        let reserved = await AssetInventory.reservedLocales
        for locale in reserved {
            await AssetInventory.release(reservedLocale: locale)
        }
    }
}
