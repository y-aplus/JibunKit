#if os(iOS)
import JibunKitCore
import SwiftUI

/// Shows whether iOS opens the App Group folder and which groups the installed
/// app was signed with. It only reads.
struct SharedStorageScreen: View {
    @State private var diagnosis: SharedStorageDiagnosis?

    var body: some View {
        List {
            if let diagnosis {
                Section {
                    if diagnosis.isAvailable {
                        Label("The shared folder is available", systemImage: "checkmark.circle")
                    } else {
                        Label("The shared folder isn’t available", systemImage: "exclamationmark.triangle")
                    }
                } footer: {
                    if !diagnosis.isAvailable {
                        Text("Receiving from the share sheet and showing data in widgets may not work. Mini apps may be saving their data in the app’s own folder, so don’t delete JibunKit, and export a backup before you install it again.")
                    }
                }
                .accessibilityIdentifier("sharedStorage.status")
                Section {
                    Text(verbatim: diagnosis.report)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .accessibilityIdentifier("sharedStorage.report")
                    ShareLink(item: diagnosis.report) {
                        Label("Share the Details", systemImage: "square.and.arrow.up")
                    }
                } header: {
                    Text("Details")
                } footer: {
                    Text("The details can include your Apple developer team ID. Don’t post them publicly.")
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Shared Storage")
        .navigationBarTitleDisplayMode(.inline)
        .task { await check() }
        .refreshable { await check() }
    }

    private func check() async {
        diagnosis = await Task.detached { SharedStorageDiagnosis.current() }.value
    }
}
#endif
