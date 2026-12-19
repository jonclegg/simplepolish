import SwiftUI

/// One big Record button in the middle, Undo and Polish either side, a status
/// line above and a Keyboard button below that switches to the next keyboard.
struct KeyboardView: View {
    static let height: CGFloat = 236

    let model: KeyboardModel

    /// Bumped on each Record tap, to send a ripple out from the mic.
    @State private var ripples = 0

    var body: some View {
        VStack(spacing: 0) {
            statusLine
                .frame(height: 32)
            HStack {
                SideButton(title: "Undo", systemImage: "arrow.uturn.backward", tint: .primary, action: model.undo)
                    .accessibilityIdentifier("keyboardUndo")
                    .disabled(!model.canUndo)
                    .opacity(model.canUndo ? 1 : 0.35)
                    .scaleEffect(model.canUndo ? 1 : 0.92)
                    .animation(.spring(response: 0.4, dampingFraction: 0.5), value: model.canUndo)
                    .frame(maxWidth: .infinity)
                micButton
                SideButton(title: "Polish", systemImage: "wand.and.stars", tint: .blue, action: model.polish)
                    .overlay(alignment: .top) {
                        SpinningRing()
                            .frame(width: 72, height: 72)
                            .offset(y: -6)
                            .opacity(model.job == .polish ? 1 : 0)
                            .animation(.easeInOut(duration: 0.25), value: model.job)
                            .allowsHitTesting(false)
                    }
                    .accessibilityIdentifier("keyboardPolish")
                    .frame(maxWidth: .infinity)
                    .opacity(model.job == .record ? 0.4 : 1)
            }
            .frame(maxHeight: .infinity)
            HStack {
                Button(action: model.nextKeyboard) {
                    Label("Keyboard", systemImage: "globe")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .contentShape(Capsule())
                }
                .buttonStyle(SquishStyle())
                .foregroundStyle(.secondary)
                .accessibilityLabel("Switch to your other keyboard")
                .accessibilityIdentifier("keyboardNext")
                if model.offersBigPolish {
                    Spacer()
                    Button(action: model.bigPolish) {
                        Label("Big Polish", systemImage: "wand.and.stars.inverse")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .frame(height: 32)
                            .background(Capsule().fill(Color.purple.opacity(0.15)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(SquishStyle())
                    .foregroundStyle(.purple)
                    .opacity(model.isWorking ? 0.4 : 1)
                    .accessibilityIdentifier("keyboardBigPolish")
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .frame(height: Self.height)
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: model.notice)
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: model.hasWaitingRecording)
    }

    // MARK: - Record

    private var micButton: some View {
        let busy = model.job == .record
        return VStack(spacing: 8) {
            Button {
                ripples += 1
                model.record()
            } label: {
                Image(systemName: "mic.fill")
                    .font(.system(size: 42, weight: .semibold))
                    .foregroundStyle(busy ? Color.red : .white)
                    .symbolEffect(.pulse, isActive: busy)
                    .frame(width: 112, height: 112)
                    .background {
                        Circle()
                            .fill(busy ? Color(.systemBackground) : Color.red)
                            .shadow(color: .red.opacity(busy ? 0 : 0.35), radius: 11, y: 6)
                    }
                    .background { Ripple(trigger: ripples) }
                    .scaleEffect(busy ? 0.9 : 1)
                    .animation(.spring(response: 0.45, dampingFraction: 0.6), value: busy)
            }
            .buttonStyle(SquishStyle())
            .accessibilityLabel("Record")
            .accessibilityIdentifier("keyboardRecord")
            Text("Record")
                .font(.footnote.weight(.semibold))
        }
        .opacity(model.job == .polish ? 0.4 : 1)
    }

    // MARK: - Status

    @ViewBuilder
    private var statusLine: some View {
        ZStack {
            if model.hasWaitingRecording && !model.isWorking {
                Button(action: model.typeRecording) {
                    Label("Type what you said", systemImage: "text.insert")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(Capsule().fill(Color.red.opacity(0.15)))
                }
                .buttonStyle(SquishStyle())
                .foregroundStyle(.red)
                .accessibilityIdentifier("typeRecording")
                .transition(.statusLine)
            } else {
                notice
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var notice: some View {
        switch model.notice {
        case .working(let text):
            // Moving dots in place of the "…", which stays in what VoiceOver and the UI tests read.
            HStack(spacing: 6) {
                Text(text.replacingOccurrences(of: "…", with: ""))
                BouncingDots()
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityIdentifier("keyboardNotice")
            .id(text)
            .transition(.statusLine)
        case .done(let text):
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .symbolEffect(.bounce, options: .nonRepeating, value: text)
                Text(text)
            }
            .font(.footnote.weight(.medium))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityIdentifier("keyboardNotice")
            .id(text)
            .transition(.statusLine)
        case .message(let text):
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("keyboardNotice")
                .id(text)
                .transition(.statusLine)
        case nil:
            Color.clear
        }
    }
}

// MARK: - Pieces

/// A round button with its name underneath.
private struct SideButton: View {
    let title: String
    let systemImage: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            Button(action: action) {
                Image(systemName: systemImage)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 60, height: 60)
                    .background(Circle().fill(Color(.systemBackground)).shadow(color: .black.opacity(0.18), radius: 0, y: 1))
            }
            .buttonStyle(SquishStyle())
            .accessibilityLabel(title)
            Text(title)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

/// Squashes a little while pressed and springs back on release.
private struct SquishStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.5), value: configuration.isPressed)
    }
}

/// A ring that sweeps round the Polish button while it works.
private struct SpinningRing: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            let turns = timeline.date.timeIntervalSinceReferenceDate / 0.9
            Circle()
                .trim(from: 0, to: 0.7)
                .stroke(
                    AngularGradient(colors: [.blue.opacity(0), .blue, .purple], center: .center,
                                    startAngle: .zero, endAngle: .degrees(252)),
                    style: StrokeStyle(lineWidth: 3, lineCap: .round)
                )
                .rotationEffect(.degrees(turns.truncatingRemainder(dividingBy: 1) * 360))
        }
    }
}

/// A ring that grows out of the mic and fades, once per tap.
private struct Ripple: View {
    let trigger: Int
    @State private var grown = true

    var body: some View {
        Circle()
            .stroke(Color.red, lineWidth: 2)
            .scaleEffect(grown ? 1.5 : 1)
            .opacity(grown ? 0 : 0.6)
            .onChange(of: trigger) {
                var reset = Transaction()
                reset.disablesAnimations = true
                withTransaction(reset) { grown = false }
                DispatchQueue.main.async {
                    withAnimation(.easeOut(duration: 0.6)) { grown = true }
                }
            }
    }
}

/// Three dots that rise and fall in turn.
private struct BouncingDots: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { index in
                    let wave = max(0, sin((time - Double(index) * 0.15) * 2 * .pi))
                    Circle()
                        .frame(width: 5, height: 5)
                        .offset(y: -3 * wave)
                        .opacity(0.3 + 0.7 * wave)
                }
            }
        }
    }
}

private extension AnyTransition {
    /// The old line slides up and out as the new one slides up and in.
    static var statusLine: AnyTransition {
        .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 6)),
            removal: .opacity.combined(with: .offset(y: -6))
        )
    }
}
