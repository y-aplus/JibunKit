#if os(iOS)
import SwiftUI

/// The builds GitHub still keeps, so an earlier one can be installed again.
struct BuilderPublishedBuildsView: View {
    @Bindable var model: BuilderModel
    @State private var confirming: PublishedBuild?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                if model.publishedBuilds.isEmpty {
                    if model.isLoadingPublishedBuilds {
                        HStack {
                            ProgressView()
                            Text("Loading builds…", bundle: .module)
                        }
                    } else {
                        Text("GitHub keeps no builds of this branch.", bundle: .module).foregroundStyle(.secondary)
                    }
                }
                ForEach(model.publishedBuilds) { build in
                    Button { confirming = build } label: { row(build) }
                        .disabled(!model.canBuild)
                        .accessibilityIdentifier("builder.publishedBuild.\(build.id)")
                }
            } footer: {
                Text("GitHub keeps the five newest builds.", bundle: .module)
            }
            if model.isWorking {
                HStack {
                    ProgressView()
                    Text("Downloading the IPA…", bundle: .module)
                }
            }
            if model.isError, let message = model.message {
                Section { Text(verbatim: message).foregroundStyle(.red) }
            }
        }
        .navigationTitle(Text("Choose Another Build", bundle: .module))
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.loadPublishedBuilds() }
        .refreshable { await model.loadPublishedBuilds() }
        .alert(Text("Use This Build?", bundle: .module), isPresented: Binding(
            get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { build in
            Button { Task { if await model.choose(build) { dismiss() } } } label: { Text("Download and Use", bundle: .module) }
            Button(role: .cancel) {} label: { Text("Cancel", bundle: .module) }
        } message: { _ in
            Text("First export a backup from Backup in the mini app list. An earlier build may not read data saved by a newer one. Then install it with SideStore over the current app; do not delete the app.",
                 bundle: .module)
        }
    }

    private func row(_ build: PublishedBuild) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: build.run.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .foregroundStyle(.primary)
                if !build.summary.isEmpty {
                    Text(verbatim: build.summary).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(verbatim: "build-\(build.id) · \(build.shortCommit)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                if build.id == model.environment.installedBuild?.runID { Text("Installed", bundle: .module) }
                if build.id == model.state.request?.run?.id { Text("Selected", bundle: .module) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}
#endif
