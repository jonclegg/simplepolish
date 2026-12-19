import SwiftUI

/// Shown while the app runs Big Polish for the keyboard: progress, then the
/// result with a reminder to go back, where the keyboard puts it in the text box.
struct BigPolishView: View {
    let model: AppModel

    private var isWorking: Bool {
        if case .working = model.bigPolish { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            List {
                switch model.bigPolish {
                case .working(let before):
                    Section {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Polishing with \(BigPolish.modelName)…")
                                .font(.headline)
                        }
                        .accessibilityIdentifier("bigPolishWorking")
                        Text("Keep SimplePolish open until it's done. Leaving stops it.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Section("Your text") {
                        Text(before).foregroundStyle(.secondary)
                    }
                case .sentToKeyboard(let before, let after):
                    Section {
                        Text("Done. Tap ◀ in the top-left corner to go back. The keyboard puts it in your text box.")
                            .font(.headline)
                            .accessibilityIdentifier("bigPolishDone")
                    }
                    Section("Polished") {
                        Text(after).textSelection(.enabled)
                    }
                    Section("Before") {
                        Text(before).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                case .failed(let message):
                    Section {
                        Text(message)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("bigPolishError")
                    }
                case .idle:
                    EmptyView()
                }
            }
            .navigationTitle("Big Polish")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close") { model.dismissBigPolish() }
                        .disabled(isWorking)
                }
            }
        }
    }
}

/// Settings for Big Polish: download or remove the model, and a box to try it in.
struct BigPolishSettings: View {
    let model: AppModel
    @AppStorage("bigPolishTryText") private var tryText = ""
    @State private var result: String?
    @State private var isPolishing = false
    @State private var seconds: Double?

    var body: some View {
        Section {
            switch model.bigPolishModel {
            case .ready:
                StatusLine(title: BigPolish.modelName, status: "Ready", systemImage: "checkmark.circle.fill", tint: .green)
                TextEditor(text: $tryText)
                    .frame(minHeight: 100)
                    .accessibilityIdentifier("bigPolishTryField")
                Button {
                    polish()
                } label: {
                    if isPolishing {
                        HStack { ProgressView(); Text("Polishing…") }
                    } else {
                        Label("Big Polish this text", systemImage: "wand.and.stars.inverse")
                    }
                }
                .disabled(isPolishing || tryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("bigPolishTryButton")
                if let result {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(result).textSelection(.enabled)
                            .accessibilityIdentifier("bigPolishTryResult")
                        if let seconds {
                            Text(String(format: "%.1f seconds", seconds))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Button("Remove Big Polish", role: .destructive) { model.removeBigPolish() }
            case .downloading(let fraction):
                ProgressView(value: fraction) {
                    Text("Downloading \(BigPolish.modelName)…")
                }
            case .checking, .preparing:
                HStack { ProgressView(); Text("Checking the download…") }
            case .failed(let message):
                Text(message).foregroundStyle(.red)
                downloadButton
            case .waiting:
                downloadButton
            }
        } header: {
            Text("Big Polish")
        } footer: {
            Text("A much bigger model that also rewrites awkward sentences. It runs in the SimplePolish app, not the keyboard: the keyboard's Big Polish button opens the app, polishes the whole text box, and you tap ◀ to go back. Takes a few seconds.")
        }
    }

    private var downloadButton: some View {
        Button {
            model.downloadBigPolish()
        } label: {
            Label("Download \(BigPolish.modelName) · \(BigPolish.sizeLabel)", systemImage: "arrow.down.circle")
        }
        .accessibilityIdentifier("bigPolishDownload")
    }

    private func polish() {
        isPolishing = true
        result = nil
        let started = Date()
        Task {
            do {
                result = try await model.bigPolishInApp(tryText)
            } catch {
                result = error.localizedDescription
            }
            seconds = Date().timeIntervalSince(started)
            isPolishing = false
        }
    }
}
