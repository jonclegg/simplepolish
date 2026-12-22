import SwiftUI

/// Shown while the app runs Polish for the keyboard: progress, then the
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
                            Text("Polishing…")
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
                        LeftAsTypedNote(parts: result.partsLeftAsTyped)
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
            .navigationTitle("Polish")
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

/// Says when part of the text was left as typed because the rewrite changed a
/// name, link or number there; empty when everything was polished.
struct LeftAsTypedNote: View {
    let parts: Int

    var body: some View {
        if parts > 0 {
            Text(parts == 1
                 ? "Polishing changed a name, link or number in one sentence, so that sentence was left as you typed it."
                 : "Polishing changed names, links or numbers in \(parts) sentences, so those were left as you typed them.")
        }
    }
}
