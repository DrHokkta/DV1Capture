import SwiftUI

struct CaptureCompleteView: View {
    let frameCount: Int
    let sessionDirectory: URL?
    let writeErrors: Int
    let onExport: () -> Void
    let onDiscard: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.75).ignoresSafeArea()

            VStack(spacing: 24) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 60))
                    .foregroundColor(.green)

                VStack(spacing: 6) {
                    Text("Capture Complete")
                        .font(.title2.bold())
                        .foregroundColor(.white)

                    Text("\(frameCount) frames captured")
                        .font(.body)
                        .foregroundColor(.white.opacity(0.7))

                    if writeErrors > 0 {
                        Text("\(writeErrors) frames had write errors")
                            .font(.caption)
                            .foregroundColor(.orange)
                    }

                    if let dir = sessionDirectory {
                        Text(dir.lastPathComponent)
                            .font(.caption.monospaced())
                            .foregroundColor(.white.opacity(0.4))
                    }
                }

                // Transfer instructions
                VStack(alignment: .leading, spacing: 8) {
                    Label("Export to OneDrive/AirDrop, then on your PC:", systemImage: "info.circle")
                        .font(.caption.bold())
                        .foregroundColor(.white.opacity(0.9))

                    Text("ns-train nerfacto \\\n  --data <session_folder> \\\n  --pipeline.model.use_depth_loss True")
                        .font(.caption.monospaced())
                        .foregroundColor(.green.opacity(0.9))
                        .padding(8)
                        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                }
                .padding(.horizontal)

                HStack(spacing: 16) {
                    Button(action: onDiscard) {
                        Label("Discard", systemImage: "trash")
                            .foregroundColor(.red)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                            .background(Color.red.opacity(0.15), in: Capsule())
                    }

                    Button(action: onExport) {
                        Label("Share Folder", systemImage: "square.and.arrow.up")
                            .foregroundColor(.white)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                            .background(Color.blue, in: Capsule())
                    }
                }
            }
            .padding(28)
            .background(
                RoundedRectangle(cornerRadius: 20)
                    .fill(.ultraThinMaterial)
            )
            .padding(24)
        }
    }
}
