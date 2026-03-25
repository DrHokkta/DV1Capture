import SwiftUI

struct ContentView: View {

    @StateObject private var captureManager = CaptureManager()
    @State private var showingShareSheet = false
    @State private var zipURL: URL?
    @State private var showCameraSettings = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            // MARK: Live AR camera feed
            ARViewContainer(captureManager: captureManager)
                .ignoresSafeArea()

            // MARK: HUD overlay
            VStack(spacing: 0) {
                topBar
                Spacer()
                bottomPanel
            }

            // MARK: Capture complete modal
            if captureManager.phase == .complete {
                CaptureCompleteView(
                    frameCount: captureManager.frameCount,
                    sessionDirectory: captureManager.sessionDirectory,
                    writeErrors: captureManager.writeErrors,
                    onExport: { startExportAndShare() },
                    onDiscard: { captureManager.discardCapture() }
                )
            }

            // MARK: Exporting spinner
            if captureManager.phase == .exporting {
                ZStack {
                    Color.black.opacity(0.6).ignoresSafeArea()
                    VStack(spacing: 16) {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .scaleEffect(1.5)
                            .tint(.white)
                        Text("Writing dataset...")
                            .font(.body.monospaced())
                            .foregroundColor(.white)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            captureManager.startARSession()
        }
        // Pause AR session when app enters background to prevent session failure
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .background:
                captureManager.pauseARSession()
            case .active:
                if captureManager.phase == .idle {
                    captureManager.startARSession()
                }
            default:
                break
            }
        }
        .sheet(isPresented: $showingShareSheet) {
            if let url = zipURL {
                ShareSheet(items: [url])
            }
        }
        .alert("Error", isPresented: Binding(
            get: { captureManager.errorMessage != nil },
            set: { if !$0 { captureManager.errorMessage = nil } }
        )) {
            Button("OK") { captureManager.errorMessage = nil }
        } message: {
            Text(captureManager.errorMessage ?? "")
        }
        .alert("Camera Access Required", isPresented: $showCameraSettings) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("DV1 Capture needs camera access for LiDAR scanning. Please enable it in Settings.")
        }
        .onReceive(captureManager.$errorMessage) { msg in
            // Detect camera permission denial from ARKit error
            if let msg, msg.lowercased().contains("camera") && msg.lowercased().contains("denied") ||
               msg?.lowercased().contains("not authorized") == true {
                showCameraSettings = true
            }
        }
    }

    // MARK: - Top bar: tracking status + frame counter

    private var topBar: some View {
        HStack {
            HStack(spacing: 6) {
                Circle()
                    .fill(trackingColor)
                    .frame(width: 8, height: 8)
                Text(captureManager.trackingState)
                    .font(.caption.monospaced())
                    .foregroundColor(.white)
            }

            Spacer()

            if captureManager.phase != .idle {
                HStack(spacing: 8) {
                    if captureManager.writeErrors > 0 {
                        Text("\(captureManager.writeErrors) err")
                            .font(.caption.monospaced())
                            .foregroundColor(.red.opacity(0.8))
                    }
                    Text("\(captureManager.frameCount) frames")
                        .font(.caption.monospaced())
                        .foregroundColor(.white.opacity(0.8))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private var trackingColor: Color {
        switch captureManager.trackingState {
        case "Tracking OK": return .green
        case let s where s.contains("Move"):  return .orange
        case "Interrupted": return .red
        default: return .yellow
        }
    }

    // MARK: - Bottom panel: guidance + controls

    private var bottomPanel: some View {
        VStack(spacing: 12) {
            if captureManager.phase != .idle {
                ArcGuidanceView(phase: captureManager.phase)
            }

            HStack(spacing: 14) {
                if captureManager.phase == .idle {
                    Button(action: { captureManager.beginCapture() }) {
                        Label("Start Capture", systemImage: "record.circle")
                    }
                    .buttonStyle(DV1PrimaryButton())

                } else if captureManager.phase.isActivePass {
                    Button(action: { captureManager.finishCapture() }) {
                        Label("Stop", systemImage: "stop.circle")
                    }
                    .buttonStyle(DV1SecondaryButton())

                    Button(action: { captureManager.advancePass() }) {
                        Label(nextPassLabel, systemImage: "arrow.right.circle.fill")
                    }
                    .buttonStyle(DV1PrimaryButton())
                }
            }
            .padding(.bottom, 32)
        }
    }

    private var nextPassLabel: String {
        switch captureManager.phase {
        case .pass1: return "Pass 2"
        case .pass2: return "Pass 3"
        case .pass3: return "Pass 4"
        case .pass4: return "Finish"
        default:     return "Next"
        }
    }

    // MARK: - Export flow

    private func startExportAndShare() {
        Task {
            await captureManager.exportNerfstudioDataset()
            guard let dir = captureManager.exportedDirectoryURL else { return }

            // Zip the session directory for reliable sharing across all targets.
            // NSFileCoordinator with .forUploading auto-creates a zip for directories.
            let coordinator = NSFileCoordinator()
            var coordError: NSError?
            coordinator.coordinate(readingItemAt: dir, options: .forUploading, error: &coordError) { tempZipURL in
                let dest = FileManager.default.temporaryDirectory
                    .appendingPathComponent(dir.lastPathComponent + ".zip")
                try? FileManager.default.removeItem(at: dest)
                try? FileManager.default.copyItem(at: tempZipURL, to: dest)
                self.zipURL = dest
                self.showingShareSheet = true
            }
            if let coordError {
                captureManager.errorMessage = "Zip failed: \(coordError.localizedDescription)"
            }
        }
    }
}

// MARK: - Button styles

struct DV1PrimaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.body, design: .rounded).weight(.semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .background(Color.blue.opacity(configuration.isPressed ? 0.7 : 1.0), in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
    }
}

struct DV1SecondaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.body, design: .rounded).weight(.semibold))
            .foregroundColor(.white.opacity(0.8))
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .background(Color.white.opacity(configuration.isPressed ? 0.1 : 0.15), in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
    }
}
