import SwiftUI

// MARK: - Pass progress bar shown during extraoral stone model capture

struct ArcGuidanceView: View {
    let phase: CapturePhase

    private let passes: [CapturePhase] = [.pass1, .pass2, .pass3, .pass4]

    var body: some View {
        VStack(spacing: 10) {
            // Pass step indicators
            HStack(spacing: 0) {
                ForEach(passes, id: \.self) { pass in
                    ArcStep(
                        arc: pass,
                        currentPhase: phase,
                        isActive: phase == pass,
                        isDone: isDone(pass)
                    )
                    if pass != .pass4 {
                        Rectangle()
                            .fill(isDone(pass) ? Color.green : Color.white.opacity(0.2))
                            .frame(height: 2)
                            .frame(maxWidth: 28)
                    }
                }
            }
            .padding(.horizontal, 16)

            // Current instruction
            Text(phase.instruction)
                .font(.caption)
                .foregroundColor(.white.opacity(0.8))
                .multilineTextAlignment(.center)
                .padding(.horizontal)
        }
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 16)
    }

    private func isDone(_ pass: CapturePhase) -> Bool {
        // Only pass phases matter here — .complete/.exporting are never visible
        // in ArcGuidanceView (it's only rendered during active passes)
        let order: [CapturePhase] = [.pass1, .pass2, .pass3, .pass4]
        guard let passIdx = order.firstIndex(of: pass),
              let curIdx  = order.firstIndex(of: phase) else { return false }
        return curIdx > passIdx
    }
}

// MARK: - Individual pass step bubble

struct ArcStep: View {
    let arc: CapturePhase
    let currentPhase: CapturePhase
    let isActive: Bool
    let isDone: Bool

    var label: String {
        switch arc {
        case .pass1: return "1"
        case .pass2: return "2"
        case .pass3: return "3"
        case .pass4: return "4"
        default:     return "?"
        }
    }

    var subtitle: String {
        switch arc {
        case .pass1: return "Level"
        case .pass2: return "30°"
        case .pass3: return "60°"
        case .pass4: return "Top"
        default:     return ""
        }
    }

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                Circle()
                    .fill(isDone ? Color.green : isActive ? Color.blue : Color.white.opacity(0.15))
                    .frame(width: 40, height: 40)

                if isDone {
                    Image(systemName: "checkmark")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white)
                } else {
                    Text(label)
                        .font(.system(size: 18, weight: .semibold, design: .rounded))
                        .foregroundColor(isActive ? .white : .white.opacity(0.5))
                }
            }
            .overlay {
                if isActive {
                    Circle()
                        .stroke(Color.blue.opacity(0.6), lineWidth: 2)
                        .scaleEffect(1.2)
                        .animation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true), value: isActive)
                }
            }

            Text(subtitle)
                .font(.caption2)
                .foregroundColor(isActive ? .white : .white.opacity(0.4))
        }
    }
}

// MARK: - Preview
#Preview {
    ZStack {
        Color.black.ignoresSafeArea()
        ArcGuidanceView(phase: .pass2)
    }
}
