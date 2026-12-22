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
                case .sentToKeyboard(let before, let result):
                    Section {
                        Text("Done. Tap ◀ in the top-left corner to go back. The keyboard puts it in your text box.")
                            .font(.headline)
                            .accessibilityIdentifier("bigPolishDone")
                    }
                    Section {
                        Text(result.text).textSelection(.enabled)
                    } header: {
                        Text("Polished")
                    } footer: {
                        NamesKeptNote(pieces: result.piecesWithNamesKept)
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

/// Says when the regular Polish cleaned part of the text because Big Polish
/// changed a name or lost a link or number there; empty when Big Polish did it all.
struct NamesKeptNote: View {
    let pieces: Int

    var body: some View {
        if pieces > 0 {
            Text(pieces == 1
                 ? "Big Polish changed a name, link or number in one part, so regular Polish cleaned that part instead."
                 : "Big Polish changed names, links or numbers in \(pieces) parts, so regular Polish cleaned those parts instead.")
        }
    }
}

/// Settings for Big Polish: download or remove the model, and a box to try it.
struct BigPolishSettings: View {
    let model: AppModel
    @AppStorage("bigPolishTryText") private var tryText = ""
    @AppStorage(BigPolish.halfSizeSetting) private var usesHalfSize = true

    var body: some View {
        Section {
            if !BigPolish.isAvailable {
                Text(BigPolish.Failure.unavailable.localizedDescription)
                    .foregroundStyle(.secondary)
            } else {
                modelRows
            }
        } header: {
            Text("Big Polish")
        } footer: {
            Text("A much bigger model that also rewrites awkward sentences. It runs in the SimplePolish app, not the keyboard. After you open SimplePolish, it stays ready behind your other apps for 30 minutes, so the keyboard's Big Polish works right where you're typing. If it isn't ready, Big Polish opens SimplePolish; tap ◀ to go back. Longer messages can take a minute in the background.")
        }
    }

    @ViewBuilder
    private var modelRows: some View {
        switch model.bigPolishModel {
        case .ready:
            StatusLine(title: BigPolish.modelName, status: "Ready", systemImage: "checkmark.circle.fill", tint: .green)
            if BigPolish.hasHalfSize {
                Toggle("Use the half-size model", isOn: $usesHalfSize)
                    .accessibilityIdentifier("bigPolishHalfSize")
            }
            TextEditor(text: $tryText)
                .frame(minHeight: 100)
                .accessibilityIdentifier("bigPolishTryField")
            Button {
                model.tryBigPolish(tryText)
            } label: {
                if model.bigPolishTry == .working {
                    HStack { ProgressView(); Text("Polishing…") }
                } else {
                    Label("Big Polish this text", systemImage: "wand.and.stars.inverse")
                }
            }
            .disabled(model.bigPolishTry == .working || tryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("bigPolishTryButton")
            tryResult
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
    }

    @ViewBuilder
    private var tryResult: some View {
        switch model.bigPolishTry {
        case .done(let result, let seconds):
            VStack(alignment: .leading, spacing: 6) {
                Text(result.text).textSelection(.enabled)
                    .accessibilityIdentifier("bigPolishTryResult")
                NamesKeptNote(pieces: result.piecesWithNamesKept)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(String(format: "%.1f seconds", seconds))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .failed(let message):
            Text(message).foregroundStyle(.red)
        case .idle, .working:
            EmptyView()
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
}
