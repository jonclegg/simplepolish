import SwiftUI

/// Full screen while recording: a timer, a waveform that follows your voice, and Stop.
struct RecordingView: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            Text("Listening")
                .font(.headline)
                .foregroundStyle(.white.opacity(0.6))
                .padding(.top, 60)
            Text(Duration.seconds(model.recorder.elapsed).formatted(.time(pattern: .minuteSecond)))
                .font(.system(size: 56, weight: .light))
                .monospacedDigit()
                .foregroundStyle(.white)
                .contentTransition(.numericText())
                .animation(.default, value: Int(model.recorder.elapsed))
                .padding(.top, 18)
                .accessibilityIdentifier("recordingStatus")
            Waveform(levels: model.recorder.levels)
                .frame(height: 120)
                .padding(.top, 30)
            Spacer()
            Text("Tap to finish")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.6))
                .padding(.bottom, 18)
            Button {
                Task { await model.toggleRecording() }
            } label: {
                ZStack {
                    Circle().stroke(.white, lineWidth: 4)
                    RoundedRectangle(cornerRadius: 8).fill(.red).frame(width: 32, height: 32)
                }
                .frame(width: 84, height: 84)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Stop")
            .accessibilityIdentifier("stopRecording")
            .padding(.bottom, 50)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.05).ignoresSafeArea())
    }
}

/// Bars for the latest loudness readings, tallest in the middle, newest on the right.
private struct Waveform: View {
    let levels: [Double]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(levels.enumerated()), id: \.offset) { index, level in
                let middle = Double(levels.count - 1) / 2
                let weight = 1 - abs(Double(index) - middle) / (middle + 1) * 0.6
                Capsule()
                    .fill(LinearGradient(colors: [Color(red: 1, green: 0.42, blue: 0.38), .red], startPoint: .top, endPoint: .bottom))
                    .frame(width: 5, height: 6 + 114 * level * weight)
            }
        }
        .animation(.easeOut(duration: 0.12), value: levels)
        .accessibilityHidden(true)
    }
}

private struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.5), value: configuration.isPressed)
    }
}
