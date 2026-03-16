import SwiftUI
import os

@main
struct RealtimeTranscriptionSwiftApp: App {
    @Environment(\.scenePhase) private var scenePhase
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.realtimetranscriptionswift", category: "App")

    var body: some Scene {
        WindowGroup {
            HomeView()
                .task {
                    do {
                        _ = try await SpeechTranscriberInitializer.shared.initializeIfNeeded()
                        logger.info("Speech transcriber initializer finished prewarm")
                    } catch let error as TranscriptionError {
                        logger.error("Speech transcriber initialization failed: \(error.descriptionString, privacy: .public)")
                    } catch {
                        logger.error("Could not initialize speech transcriber: \(error.localizedDescription, privacy: .public)")
                    }
                }
                .onChange(of: scenePhase) { _, newValue in
                    logger.info("Scene phase changed to \(String(describing: newValue), privacy: .public)")
                }
        }
    }
}
