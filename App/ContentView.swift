import SwiftUI

/// Home: everything you said, newest first, each with Copy. Setup shows here
/// only while something isn't working yet; otherwise it lives in Settings.
struct ContentView: View {
    @Bindable var model: AppModel
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if !model.isSetUp {
                    Section("Setup") {
                        SetupRows(model: model)
                    }
                }
                if RecordStatus.isShown(for: model.phase) {
                    Section {
                        RecordStatus(phase: model.phase)
                    }
                }
                Section {
                    if model.history.isEmpty {
                        ContentUnavailableView(
                            "Nothing yet",
                            systemImage: "mic",
                            description: Text("Everything you Record or Polish shows up here."))
                    } else {
                        ForEach(model.history) { entry in
                            HistoryRow(entry: entry) { path.append(entry.id) }
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                        }
                        .onDelete { offsets in
                            offsets.map { model.history[$0] }.forEach(model.delete)
                        }
                    }
                }
            }
            .navigationDestination(for: History.Entry.ID.self) { identifier in
                if let entry = model.history.first(where: { $0.id == identifier }) {
                    HistoryDetailView(entry: entry, model: model)
                }
            }
            .accessibilityIdentifier("historyList")
            // The keyboard adds entries while Settings is open; pick them up on the way back.
            .onAppear { model.refresh() }
            .navigationTitle("SimplePolish")
            .safeAreaInset(edge: .bottom) {
                recordButton
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        SettingsView(model: model)
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                }
            }
        }
        // On the stack, not its root, so it shows while Settings is pushed too.
        .fullScreenCover(isPresented: .constant(model.phase == .recording)) {
            RecordingView(model: model)
        }
        .sheet(isPresented: .constant(model.bigPolish != .idle)) {
            BigPolishView(model: model)
                .interactiveDismissDisabled()
        }
    }

    private var recordButton: some View {
        Button {
            Task { await model.toggleRecording() }
        } label: {
            Image(systemName: "mic.fill")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 64, height: 64)
                .background(Circle().fill(Color.accentColor))
        }
        .disabled(model.phase == .transcribing || model.phase == .cleaning || !Transcriber.isDownloaded)
        .accessibilityIdentifier("recordButton")
        .accessibilityLabel("Record")
    }
}

/// Where a recording is after Stop. Shown on Home and next to the Try box,
/// since a recording started from the keyboard returns to whichever is open.
struct RecordStatus: View {
    let phase: AppModel.Phase

    static func isShown(for phase: AppModel.Phase) -> Bool {
        switch phase {
        case .transcribing, .cleaning, .sentToKeyboard, .failed: true
        case .idle, .recording, .done: false
        }
    }

    var body: some View {
        switch phase {
        case .transcribing:
            Label("Listening back…", systemImage: "waveform")
                .font(.subheadline)
        case .cleaning:
            Label("Cleaning up…", systemImage: "wand.and.stars")
                .font(.subheadline)
        case .sentToKeyboard(let text):
            VStack(alignment: .leading, spacing: 8) {
                Text("Tap ◀ in the top-left corner to go back. The keyboard cleans it up and types it.")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("sentToKeyboard")
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        case .failed(let message):
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.red)
                .accessibilityIdentifier("recordError")
        case .idle, .recording, .done:
            EmptyView()
        }
    }
}
