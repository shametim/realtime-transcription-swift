import SwiftUI

struct TranscriptView: View {
    let session: TranscriptSession

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let interruptionMessage = session.interruptionMessage {
                Text(interruptionMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            ScrollView {
                Text(session.displayedTranscript)
                    .font(.title)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button {
                handleRecordingButtonTap()
            } label: {
                Label(recordButtonTitle, systemImage: recordButtonSystemImage)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
        }
        .padding(20)
    }

    private var recordButtonTitle: String {
        session.isRecording ? "Stop" : "Record"
    }

    private var recordButtonSystemImage: String {
        session.isRecording ? "pause.fill" : "record.circle"
    }

    private func handleRecordingButtonTap() {
        if session.isRecording {
            session.stop()
        } else {
            session.start()
        }
    }
}
