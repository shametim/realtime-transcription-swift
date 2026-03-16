import AVFoundation
import Foundation

enum TranscriptionState {
    case transcribing
    case notTranscribing
}

enum TranscriptionError: Error {
    case couldNotDownloadModel
    case failedToSetupRecognitionStream
    case invalidAudioDataType
    case localeNotSupported
    case noInternetForModelDownload
    case audioFilePathNotFound

    var descriptionString: String {
        switch self {
        case .couldNotDownloadModel:
            "Could not download the model."
        case .failedToSetupRecognitionStream:
            "Could not set up the speech recognition stream."
        case .invalidAudioDataType:
            "Unsupported audio format."
        case .localeNotSupported:
            "This locale is not yet supported by SpeechAnalyzer."
        case .noInternetForModelDownload:
            "The model could not be downloaded because the user is not connected to internet."
        case .audioFilePathNotFound:
            "Couldn't write audio to file."
        }
    }
}

enum RecordingState: Equatable {
    case stopped
    case recording
    case paused
}

struct AudioBuffer: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
}

struct TranscriptChunk: Sendable {
    let text: String
    let isFinal: Bool
}

extension Recorder {
    func isAuthorized() async -> Bool {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
            return true
        }

        return await AVCaptureDevice.requestAccess(for: .audio)
    }
}
