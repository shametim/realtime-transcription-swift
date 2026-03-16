import AVFoundation
import Foundation
import Speech

actor SpeechTranscriberInitializer {
    static let shared = SpeechTranscriberInitializer()

    private var cachedAnalyzerFormat: AVAudioFormat?
    private var initializationTask: Task<AVAudioFormat?, Error>?

    func initializeIfNeeded(locale: Locale = .current) async throws -> AVAudioFormat? {
        if let cachedAnalyzerFormat {
            return cachedAnalyzerFormat
        }

        if let initializationTask {
            return try await initializationTask.value
        }

        let initializationTask = Task { [locale] in
            let preset = SpeechTranscriber.Preset.progressiveTranscription
            let transcriber = SpeechTranscriber(
                locale: locale,
                transcriptionOptions: [],
                reportingOptions: preset.reportingOptions,
                attributeOptions: preset.attributeOptions
            )

            try await self.ensureModel(transcriber: transcriber, locale: locale)

            let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
            let analyzer = SpeechAnalyzer(modules: [transcriber, SpeechDetector()])

            if #available(iOS 26.0, macOS 26.0, tvOS 26.0, visionOS 26.0, *) {
                try await analyzer.prepareToAnalyze(in: analyzerFormat)
            }

            return analyzerFormat
        }

        self.initializationTask = initializationTask

        do {
            let analyzerFormat = try await initializationTask.value
            cachedAnalyzerFormat = analyzerFormat
            return analyzerFormat
        } catch {
            self.initializationTask = nil
            throw error
        }
    }

    private func ensureModel(transcriber: SpeechTranscriber, locale: Locale) async throws {
        guard await supported(locale: locale) else {
            throw TranscriptionError.localeNotSupported
        }

        if await installed(locale: locale) {
            return
        }

        try await downloadIfNeeded(for: transcriber)
    }

    private func supported(locale: Locale) async -> Bool {
        let supported = await SpeechTranscriber.supportedLocales
        return supported.map { $0.identifier(.bcp47) }.contains(locale.identifier(.bcp47))
    }

    private func installed(locale: Locale) async -> Bool {
        let installed = await Set(SpeechTranscriber.installedLocales)
        return installed.map { $0.identifier(.bcp47) }.contains(locale.identifier(.bcp47))
    }

    private func downloadIfNeeded(for module: SpeechTranscriber) async throws {
        if let downloader = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await downloader.downloadAndInstall()
        }
    }
}