import SwiftUI

struct ContentView: View {
    @Bindable var model: AppModel
    /// Kept between launches, so text left to try Polish on is still there.
    @AppStorage("tryText") private var tryText = ""
    @FocusState private var tryFieldFocused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    if !model.isSetUp {
                        setupCard
                    }
                    recordCard
                    tryCard
                    Text("Cleanup by \(S1Mini.displayName)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("SimplePolish")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        HistoryView(model: model)
                    } label: {
                        Label("History", systemImage: "clock.arrow.circlepath")
                    }
                }
            }
        }
    }

    // MARK: - Setup

    private var setupCard: some View {
        Card {
            Text("Setup")
                .font(.headline)
            ModelRow(title: "Speech model", detail: "Parakeet V3 · 483 MB", state: model.speech)
            ModelRow(title: "Cleanup model", detail: "\(S1Mini.displayName) · 484 MB", state: model.cleanup)
            if !model.isReady {
                Text("Keep SimplePolish open until both are ready. This happens once.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if case .failed = model.speech { retryButton } else if case .failed = model.cleanup { retryButton }
            Divider()
            microphoneRow
            Divider()
            keyboardRow
        }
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
                Button("Open Settings") {
                    UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
                }
                .font(.footnote.weight(.semibold))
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
                Text("1. In Settings, go to General > Keyboard > Keyboards > Add New Keyboard and pick SimplePolish.\n2. Tap SimplePolish in that list and turn on Allow Full Access, so the keyboard can use the models.\n3. Come back and switch to it in the box below with 🌐.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Open Settings") {
                    UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
                }
                .font(.footnote.weight(.semibold))
            }
        }
    }

    // MARK: - Record

    private var recordCard: some View {
        Card {
            HStack(spacing: 16) {
                Button {
                    tryFieldFocused = false
                    Task { await model.toggleRecording() }
                } label: {
                    Image(systemName: model.phase == .recording ? "stop.fill" : "mic.fill")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 76, height: 76)
                        .background(Circle().fill(model.phase == .recording ? Color.red : Color.accentColor))
                }
                .disabled(model.phase == .transcribing || model.phase == .cleaning || !Transcriber.isDownloaded)
                .accessibilityIdentifier("recordButton")
                .accessibilityLabel(model.phase == .recording ? "Stop" : "Record")
                status
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if case .sentToKeyboard(let text) = model.phase {
                ResultText(text: text)
            }
            if case .done(let entry) = model.phase {
                ResultText(text: entry.after)
                Button("Copy") { UIPasteboard.general.string = entry.after }
                    .font(.subheadline.weight(.semibold))
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        switch model.phase {
        case .idle:
            Text("Tap to record. Or use Record on the keyboard to type straight into any app.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        case .recording:
            Text("\(Duration.seconds(model.recorder.elapsed).formatted(.time(pattern: .minuteSecond))) · Tap to stop")
                .font(.headline)
                .monospacedDigit()
                .accessibilityIdentifier("recordingStatus")
        case .transcribing:
            Label("Listening back…", systemImage: "waveform")
                .font(.subheadline)
        case .cleaning:
            Label("Cleaning up…", systemImage: "wand.and.stars")
                .font(.subheadline)
        case .sentToKeyboard:
            Text("Tap ◀ in the top-left corner to go back. The keyboard cleans it up and types it.")
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("sentToKeyboard")
        case .done:
            Text("Saved to History.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        case .failed(let message):
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.red)
                .accessibilityIdentifier("recordError")
        }
    }

    // MARK: - Try it

    private var tryCard: some View {
        Card {
            Text("Try the keyboard")
                .font(.headline)
            Text("Type something messy, switch to SimplePolish with 🌐, and tap Polish.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            TextEditor(text: $tryText)
                .focused($tryFieldFocused)
                .frame(minHeight: 120)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemGroupedBackground)))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(.separator)))
                .accessibilityIdentifier("tryField")
        }
    }
}

// MARK: - Pieces

private struct Card<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16).fill(Color(.systemBackground)))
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

private struct StatusLine: View {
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

private struct ResultText: View {
    let text: String

    var body: some View {
        Text(text)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemGroupedBackground)))
            .accessibilityIdentifier("resultText")
    }
}
