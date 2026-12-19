import SwiftUI

private struct CopyButton: View {
    let text: String
    @State private var copiedAt: Date?

    var body: some View {
        Button {
            UIPasteboard.general.string = text
            copiedAt = Date()
        } label: {
            ZStack {
                Label("Copy", systemImage: "doc.on.doc").opacity(copiedAt == nil ? 1 : 0)
                Label("Copied", systemImage: "checkmark").opacity(copiedAt == nil ? 0 : 1)
            }
            .foregroundStyle(copiedAt == nil ? Color.accentColor : .green)
            .frame(minHeight: 44)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(copiedAt == nil ? "Copy" : "Copied")
        .accessibilityIdentifier("copyEntry")
        .sensoryFeedback(.success, trigger: copiedAt) { _, date in date != nil }
        .onChange(of: text) { copiedAt = nil }
        .task(id: copiedAt) {
            guard copiedAt != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copiedAt = nil }
        }
    }
}

struct HistoryRow: View {
    let entry: History.Entry
    let edit: () -> Void

    private var source: Label<Text, Image> {
        switch entry.kind {
        case .record: Label("Record", systemImage: "waveform")
        case .polish: Label("Polish", systemImage: "wand.and.stars")
        case .bigPolish: Label("Big Polish", systemImage: "sparkles")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: edit) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        source.fontWeight(.semibold)
                        if entry.undone { Text("Undone") }
                        Spacer()
                        Text(entry.date, format: .relative(presentation: .named))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Text(entry.after)
                        .lineLimit(4)
                        .lineSpacing(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("historyEntry")
            Divider()
            HStack {
                Button(action: edit) {
                    Label("Edit", systemImage: "pencil").frame(minHeight: 44)
                }
                .buttonStyle(.borderless)
                Spacer()
                CopyButton(text: entry.after)
            }
            .font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }
}

struct HistoryDetailView: View {
    let entry: History.Entry
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var editing: Bool
    @State private var draft: String
    @State private var previous: String?
    @State private var namesKept = 0
    @State private var message: String?
    @State private var work: Task<Void, Never>?
    @State private var confirmingDiscard = false
    @State private var confirmingDelete = false

    init(entry: History.Entry, model: AppModel) {
        self.entry = entry
        self.model = model
        _draft = State(initialValue: entry.after)
    }

    private var empty: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Your text", text: Binding(get: { draft }, set: {
                        draft = $0
                        previous = nil
                        namesKept = 0
                    }), axis: .vertical)
                        .lineLimit(5...)
                        .focused($editing)
                        .disabled(work != nil)
                        .accessibilityIdentifier("historyDraft")
                        .onChange(of: draft) { message = nil }
                    Divider()
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) { actions }
                        VStack(alignment: .leading) { actions }
                    }
                    .font(.subheadline.weight(.semibold))
                    if let previous, work == nil {
                        Button("Undo polish", systemImage: "arrow.uturn.backward") {
                            draft = previous
                            self.previous = nil
                            namesKept = 0
                        }
                        .font(.subheadline)
                    }
                    NamesKeptNote(pieces: namesKept)
                    if let message {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.borderless)
            } header: {
                Text(entry.date.formatted(date: .abbreviated, time: .shortened))
            }
            Section {
                DisclosureGroup("Original") {
                    Text(entry.before).textSelection(.enabled)
                    CopyButton(text: entry.before)
                }
            }
            Section {
                Button("Delete", role: .destructive) { confirmingDelete = true }
                    .confirmationDialog("Delete this entry?", isPresented: $confirmingDelete) {
                        Button("Delete", role: .destructive) {
                            model.delete(entry)
                            dismiss()
                        }
                    }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Edit text")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(draft != entry.after)
        .toolbar {
            if draft != entry.after {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { confirmingDiscard = true }
                        .confirmationDialog("Discard your edits?", isPresented: $confirmingDiscard) {
                            Button("Discard edits", role: .destructive) { dismiss() }
                        }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    if model.save(draft, for: entry) { dismiss() }
                    else { message = "Couldn’t save this edit. Copy your text before leaving." }
                }
                .disabled(empty || work != nil || draft == entry.after)
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { editing = false }
            }
        }
        .onDisappear { work?.cancel() }
        .onChange(of: scenePhase) {
            if scenePhase == .background { work?.cancel() }
        }
    }

    @ViewBuilder private var actions: some View {
        if work != nil {
            ProgressView()
            Button("Cancel") { work?.cancel() }
        } else {
            Button("Polish", systemImage: "wand.and.stars") { polish(big: false) }
                .disabled(empty || model.cleanup != .ready)
            if model.bigPolishModel == .ready {
                Button("Big Polish", systemImage: "sparkles") { polish(big: true) }
                    .disabled(empty)
            }
            Spacer()
            CopyButton(text: draft).disabled(empty)
        }
    }

    private func polish(big: Bool) {
        editing = false
        message = nil
        work = Task {
            defer { work = nil }
            do {
                let result: String
                var protectedPieces = 0
                if big {
                    let answer = try await BigPolishEngine.shared.polish(draft)
                    result = answer.text
                    protectedPieces = answer.piecesWithNamesKept
                } else {
                    result = try await CleanupModel.clean(draft, layout: .keepTheWriters)
                }
                try Task.checkCancellation()
                namesKept = protectedPieces
                if result == draft {
                    message = "No changes needed."
                } else {
                    previous = draft
                    draft = result
                }
            } catch {
                message = Task.isCancelled ? "Polish canceled." : error.localizedDescription
            }
        }
    }
}
