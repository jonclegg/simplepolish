import SwiftUI

/// One thing you said or polished, with Copy for what was typed.
struct HistoryRow: View {
    let entry: History.Entry
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: entry.kind == .record ? "mic.fill" : "wand.and.stars")
                        .foregroundStyle(entry.kind == .record ? .red : .accentColor)
                    Text(Self.title(entry.kind))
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
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("historyEntry")
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                UIPasteboard.general.string = entry.after
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.body.weight(.semibold))
                    .frame(width: 36, height: 36)
                    .contentTransition(.symbolEffect(.replace))
            }
            // Borderless, so tapping Copy copies instead of opening the entry.
            .buttonStyle(.borderless)
            .accessibilityLabel(copied ? "Copied" : "Copy")
            .accessibilityIdentifier("copyEntry")
        }
        .padding(.vertical, 2)
    }
}

extension HistoryRow {
    static func title(_ kind: History.Entry.Kind) -> String {
        switch kind {
        case .record: "Record"
        case .polish: "Polish"
        case .bigPolish: "Big Polish"
        }
    }
}

struct HistoryDetailView: View {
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
