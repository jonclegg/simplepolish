import SwiftUI

struct HistoryView: View {
    let model: AppModel
    @State private var confirmingClear = false

    var body: some View {
        Group {
            if model.history.isEmpty {
                ContentUnavailableView(
                    "No history yet",
                    systemImage: "clock",
                    description: Text("Everything you Record or Polish shows up here."))
            } else {
                List {
                    ForEach(model.history) { entry in
                        NavigationLink {
                            HistoryDetailView(entry: entry, model: model)
                        } label: {
                            HistoryRow(entry: entry)
                        }
                    }
                    .onDelete { offsets in
                        offsets.map { model.history[$0] }.forEach(model.delete)
                    }
                }
                .accessibilityIdentifier("historyList")
            }
        }
        .navigationTitle("History")
        .toolbar {
            if !model.history.isEmpty {
                Button("Clear", role: .destructive) { confirmingClear = true }
            }
        }
        .confirmationDialog("Clear all history?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { model.deleteAllHistory() }
        } message: {
            Text("This can't be undone.")
        }
        .onAppear { model.refresh() }
    }
}

private struct HistoryRow: View {
    let entry: History.Entry

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: entry.kind == .record ? "mic.fill" : "wand.and.stars")
                    .foregroundStyle(entry.kind == .record ? .red : .accentColor)
                Text(entry.kind == .record ? "Record" : "Polish")
                    .font(.caption.weight(.semibold))
                Text(entry.date, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if entry.undone {
                    Text("Undone")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color(.tertiarySystemFill)))
                }
            }
            Text(entry.after)
                .font(.subheadline)
                .lineLimit(3)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("historyEntry")
    }
}

private struct HistoryDetailView: View {
    let entry: History.Entry
    let model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section(entry.kind == .record ? "You said" : "Before") {
                Text(entry.before).textSelection(.enabled)
                Button("Copy") { UIPasteboard.general.string = entry.before }
            }
            Section(entry.undone ? "After (undone)" : "After") {
                Text(entry.after).textSelection(.enabled)
                Button("Copy") { UIPasteboard.general.string = entry.after }
            }
            Section {
                Button("Delete", role: .destructive) {
                    model.delete(entry)
                    dismiss()
                }
            }
        }
        .navigationTitle(entry.date.formatted(date: .abbreviated, time: .shortened))
        .navigationBarTitleDisplayMode(.inline)
    }
}
