import SwiftUI

struct KeyboardView: View {
    static let height: CGFloat = 216

    let model: KeyboardModel

    var body: some View {
        VStack(spacing: 8) {
            noticeLine
            HStack(spacing: 10) {
                BigButton(title: "Record", systemImage: "mic.fill", tint: .red, action: model.record)
                    .accessibilityIdentifier("keyboardRecord")
                BigButton(title: "Polish", systemImage: "wand.and.stars", tint: .accentColor, action: model.polish)
                    .accessibilityIdentifier("keyboardPolish")
                    .overlay {
                        if model.isWorking { ProgressView().tint(.white).controlSize(.large) }
                    }
            }
            HStack {
                // Shown on every iPhone: on ones without a Home button iOS hides
                // its own switch key here and puts a small globe below the keyboard.
                Button(action: model.nextKeyboard) {
                    Label("ABC", systemImage: "globe")
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(Capsule().fill(Color(.secondarySystemFill)))
                }
                .accessibilityLabel("Switch to your other keyboard")
                .accessibilityIdentifier("keyboardNext")
                Spacer()
                Button(action: model.undo) {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(Capsule().fill(Color(.secondarySystemFill)))
                }
                .accessibilityIdentifier("keyboardUndo")
                .disabled(!model.canUndo)
                .opacity(model.canUndo ? 1 : 0.35)
            }
            .font(.body.weight(.medium))
            .foregroundStyle(.primary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(height: Self.height)
    }

    @ViewBuilder
    private var noticeLine: some View {
        if model.hasWaitingRecording && !model.isWorking {
            Button(action: model.typeRecording) {
                Label("Type what you said", systemImage: "text.insert")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .background(Capsule().fill(Color.red.opacity(0.15)))
            }
            .foregroundStyle(.red)
            .accessibilityIdentifier("typeRecording")
            .frame(maxWidth: .infinity, minHeight: 32)
        } else {
            noticeText
        }
    }

    private var noticeText: some View {
        Group {
            switch model.notice {
            case .working(let text): Text(text)
            case .message(let text): Text(text)
            case nil: Text(" ")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .lineLimit(2)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: 32)
        .accessibilityIdentifier("keyboardNotice")
    }
}

private struct BigButton: View {
    let title: String
    let systemImage: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 30, weight: .semibold))
                Text(title)
                    .font(.headline)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 14).fill(tint))
        }
        .accessibilityLabel(title)
    }
}
