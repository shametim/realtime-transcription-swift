import SwiftUI

struct HomeView: View {
    @State private var transcriptSession = TranscriptSession()

    var body: some View {
        TranscriptView(session: transcriptSession)
    }
}

#Preview {
    HomeView()
}
