import SwiftUI

struct ContentView: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 24) {
            Text("SimplePolish")
                .font(.largeTitle.bold())
                .frame(maxWidth: .infinity, alignment: .leading)
            if model.setup == .ready {
                recordSection
            } else {
                setupSection
            }
            Spacer()
            keyboardHelp
            Text("Cleanup by \(S1Mini.displayName)")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(20)
    }

    // MARK: - Setup

    private var setupSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Getting ready")
                .font(.headline)
            Text("SimplePolish downloads two models, about 1 GB, once. Everything runs on this iPhone after that.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            ProgressView("Speech model", value: model.speechProgress)
            ProgressView("Cleanup model", value: model.cleanupProgress)
            if case .failed(let message) = model.setup {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.red)
                Button("Try again") { model.prepare() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Record

    private var recordSection: some View {
        VStack(spacing: 20) {
            Button {
                Task { await model.toggleRecording() }
            } label: {
                Image(systemName: model.phase == .recording ? "stop.fill" : "mic.fill")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 120, height: 120)
                    .background(Circle().fill(model.phase == .recording ? Color.red : Color.accentColor))
            }
            .disabled(model.phase == .working)
            .accessibilityLabel(model.phase == .recording ? "Stop" : "Record")
            status
        }
        .padding(.top, 24)
    }

    @ViewBuilder
    private var status: some View {
        switch model.phase {
        case .idle:
            Text("Tap to record")
                .foregroundStyle(.secondary)
        case .recording:
            Text("\(Duration.seconds(model.recorder.elapsed).formatted(.time(pattern: .minuteSecond))) · Tap to stop")
                .monospacedDigit()
        case .working:
            ProgressView("Cleaning up…")
        case .done(let text):
            VStack(spacing: 12) {
                if model.isForKeyboard {
                    Text("Tap ◀ in the top-left corner to go back. The keyboard types it.")
                        .font(.subheadline.weight(.semibold))
                        .multilineTextAlignment(.center)
                }
                ScrollView {
                    Text(text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 200)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
                Button("Copy") { UIPasteboard.general.string = text }
            }
        case .failed(let message):
            Text(message)
                .foregroundStyle(.red)
                .multilineTextAlignment(.center)
        }
    }

    // MARK: - Keyboard help

    private var keyboardHelp: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Add the keyboard")
                .font(.headline)
            Text("In Settings, go to General > Keyboard > Keyboards > Add New Keyboard and pick SimplePolish. Then tap SimplePolish there and turn on Allow Full Access, which lets the keyboard read the models this app downloads.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("Open Settings") {
                UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
            }
            .font(.footnote)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
