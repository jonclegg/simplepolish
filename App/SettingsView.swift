import SwiftUI

/// Setup status, the box to try the keyboard in, and clearing history.
struct SettingsView: View {
    @Bindable var model: AppModel
    /// Kept between launches, so text left to try Polish on is still there.
    @AppStorage("tryText") private var tryText = ""
    @State private var confirmingClear = false

    var body: some View {
        List {
            Section("Setup") {
                SetupRows(model: model)
            }
            Section {
                if RecordStatus.isShown(for: model.phase) {
                    RecordStatus(phase: model.phase)
                }
                TextEditor(text: $tryText)
                    .frame(minHeight: 120)
                    .accessibilityIdentifier("tryField")
            } header: {
                Text("Try the keyboard")
            } footer: {
                Text("Type something messy, switch to SimplePolish with 🌐, and tap Polish. After you open SimplePolish, it stays ready behind your other apps for 30 minutes, so Polish works right where you're typing. If it isn't ready, Polish opens SimplePolish; tap ◀ to go back.")
            }
            Section {
                Button("Clear History", role: .destructive) { confirmingClear = true }
                    .disabled(model.history.isEmpty)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Settings")
        .confirmationDialog("Clear all history?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { model.deleteAllHistory() }
        } message: {
            Text("This can't be undone.")
        }
    }
}

/// The models, the microphone and the keyboard, each with what to do if it isn't ready.
struct SetupRows: View {
    let model: AppModel

    var body: some View {
        ModelRow(title: "Speech model", detail: "Parakeet V3 · 483 MB", state: model.speech)
        ModelRow(title: "Polish model", detail: "Gemma 4 E2B, trained for SimplePolish · \(BigPolish.sizeLabel)", state: model.polishModel)
        if model.speech != .ready {
            Text("Keep SimplePolish open until the speech model is ready. This happens once.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if case .failed = model.speech { retryButton }
        microphoneRow
        keyboardRow
    }

    private var retryButton: some View {
        Button("Try again") { model.prepare() }
            .buttonStyle(.borderedProminent)
    }

    @ViewBuilder
    private var microphoneRow: some View {
        switch model.microphone {
        case .granted:
            StatusLine(title: "Microphone", status: "Allowed", systemImage: "checkmark.circle.fill", tint: .green)
        case .denied:
            VStack(alignment: .leading, spacing: 8) {
                StatusLine(title: "Microphone", status: "Not allowed", systemImage: "xmark.circle", tint: .red)
                Text("Record needs the microphone. Turn it on for SimplePolish in Settings.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                openSettingsButton
            }
        default:
            HStack {
                StatusLine(title: "Microphone", status: "", systemImage: "circle", tint: .secondary)
                Button("Allow") { Task { await model.requestMicrophone() } }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("allowMicrophone")
            }
        }
    }

    @ViewBuilder
    private var keyboardRow: some View {
        if model.keyboardLastSeen != nil {
            StatusLine(title: "Keyboard", status: "Ready", systemImage: "checkmark.circle.fill", tint: .green)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                StatusLine(title: "Keyboard", status: "Not set up yet", systemImage: "circle", tint: .secondary)
                Text("1. In Settings, go to General > Keyboard > Keyboards > Add New Keyboard and pick SimplePolish.\n2. Tap SimplePolish in that list and turn on Allow Full Access, so the keyboard can use the models.\n3. Come back, open ⚙︎ Settings here, and switch to it in the Try box with 🌐.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                openSettingsButton
            }
        }
    }

    private var openSettingsButton: some View {
        Button("Open Settings") {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        }
        .font(.footnote.weight(.semibold))
        .buttonStyle(.borderless)
    }
}

private struct ModelRow: View {
    let title: String
    let detail: String
    let state: AppModel.ModelState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                statusLabel
            }
            if case .downloading(let fraction) = state {
                ProgressView(value: fraction)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("\(title) \(statusText)")
    }

    private var statusText: String {
        switch state {
        case .waiting: "Waiting"
        case .downloading(let fraction): "Downloading \(Int(fraction * 100))%"
        case .checking: "Checking download…"
        case .preparing: "Preparing for this iPhone…"
        case .ready: "Ready"
        case .failed(let message): message
        }
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch state {
        case .ready:
            Label(statusText, systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.subheadline)
        case .failed:
            Text(statusText)
                .foregroundStyle(.red)
                .font(.caption)
                .multilineTextAlignment(.trailing)
        case .checking, .preparing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(statusText).font(.caption).foregroundStyle(.secondary)
            }
        case .waiting, .downloading:
            Text(statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

struct StatusLine: View {
    let title: String
    let status: String
    let systemImage: String
    let tint: Color

    var body: some View {
        HStack {
            Text(title).font(.subheadline.weight(.semibold))
            Spacer()
            Label(status, systemImage: systemImage)
                .font(.subheadline)
                .foregroundStyle(tint)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("\(title) \(status)")
    }
}
