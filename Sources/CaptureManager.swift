import ARKit
import CoreImage
import simd
import Foundation
import UIKit

// MARK: - Data Models

struct CapturedFrame {
    let index: Int
    let timestamp: TimeInterval
    let imagePath: String          // relative path e.g. "images/frame_000001.jpg"
    let depthPath: String          // relative path e.g. "depth/frame_000001.depth"
    let transform: simd_float4x4   // camera-to-world, Nerfstudio (OpenCV) convention
    let intrinsics: CameraIntrinsics
    let trackingQuality: TrackingQuality

    enum TrackingQuality: String, Codable {
        case normal, limited, notAvailable
    }
}

struct CameraIntrinsics {
    let fx, fy, cx, cy: Float
    let width, height: Int
}

// MARK: - Prepared frame data (pixel data copied, safe to cross actor boundaries)

/// Holds eagerly-copied pixel data ready for disk write.
/// All fields are value types (Data, URL) — fully Sendable-safe.
struct PreparedFrameData: Sendable {
    let jpegData: Data
    let depthData: Data
    let imageURL: URL
    let depthURL: URL
}

// MARK: - Capture Phase

enum CapturePhase: String, CaseIterable {
    case idle       = "Ready"
    case pass1      = "Pass 1 — Side level"
    case pass2      = "Pass 2 — 30° down"
    case pass3      = "Pass 3 — 60° down"
    case pass4      = "Pass 4 — Top down"
    case complete   = "Complete"
    case exporting  = "Exporting..."

    var isActivePass: Bool {
        switch self {
        case .pass1, .pass2, .pass3, .pass4: return true
        default: return false
        }
    }

    var instruction: String {
        switch self {
        case .idle:
            return "Place stone model on table. Position ~25cm away, tap Start."
        case .pass1:
            return "Orbit the model at eye level - full 360 circle, slow and steady"
        case .pass2:
            return "Orbit again angling camera 30 downward - another full circle"
        case .pass3:
            return "Orbit once more at 60 down - you should see the occlusal surface"
        case .pass4:
            return "Hover directly above the model, slowly rotate your wrist for the top view"
        case .complete:
            return "Capture complete - ready to export"
        case .exporting:
            return "Writing Nerfstudio dataset..."
        }
    }

    var arcIndex: Int {
        switch self {
        case .pass1: return 1
        case .pass2: return 2
        case .pass3: return 3
        case .pass4: return 4
        default:     return 0
        }
    }
}

// MARK: - CaptureManager

@MainActor
final class CaptureManager: NSObject, ObservableObject {

    // MARK: Published state
    @Published var phase: CapturePhase = .idle
    @Published var frameCount: Int = 0
    @Published var isSessionRunning: Bool = false
    @Published var trackingState: String = "Not started"
    @Published var errorMessage: String?
    @Published var exportedDirectoryURL: URL?
    @Published private(set) var writeErrors: Int = 0

    // MARK: Session
    let session = ARSession()

    // MARK: Capture settings
    private let targetFPS: Double = 15.0    // Optimal: enough overlap without blur
    private let maxFrames: Int = 600        // 40s at 15fps - covers all 4 orbital passes
    private let maxWriteErrors: Int = 10    // Stop capture if too many writes fail

    // MARK: Storage
    private(set) var capturedFrames: [CapturedFrame] = []
    private var failedFrameIndices: Set<Int> = []   // Indices where file write failed
    private var lastCaptureTimestamp: TimeInterval = 0
    private(set) var sessionDirectory: URL?
    private let fileWriter = FileWriter()
    private let haptic = UIImpactFeedbackGenerator(style: .medium)

    // MARK: Minimum storage — 1 GB headroom for a full capture session
    private let minimumStorageBytes: Int64 = 1_073_741_824

    // MARK: Session identity — prevents in-flight writes from a discarded session
    // from corrupting a new session's directory.
    private var captureSessionID: UUID = UUID()

    // MARK: Tracking state coalescing — avoid 30-60 MainActor tasks/sec when idle
    private var lastTrackingStateUpdate: TimeInterval = 0
    private let trackingUpdateInterval: TimeInterval = 0.25  // 4 updates/sec max

    // MARK: CIContext (reused for pixel buffer -> JPEG conversion)
    // CIContext.jpegRepresentation is fully thread-safe (no UIImage dependency)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    override init() {
        super.init()
        session.delegate = self
    }

    // MARK: - Session Directory Management

    /// Creates a fresh timestamped session directory with images/ and depth/ subdirs.
    /// Only called when a capture actually begins, not on app launch.
    private func createSessionDirectory() -> URL? {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let name = "dv1_\(Int(Date().timeIntervalSince1970))"
        let dir = docs.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(
                at: dir.appendingPathComponent("images"),
                withIntermediateDirectories: true
            )
            try FileManager.default.createDirectory(
                at: dir.appendingPathComponent("depth"),
                withIntermediateDirectories: true
            )
            return dir
        } catch {
            errorMessage = "Cannot create capture directory: \(error.localizedDescription)"
            return nil
        }
    }

    /// Deletes a session directory from disk (used when discarding a capture).
    private func deleteSessionDirectory(_ dir: URL?) {
        guard let dir else { return }
        try? FileManager.default.removeItem(at: dir)
    }

    /// Returns available storage in bytes, or nil if it can't be determined.
    private func availableStorageBytes() -> Int64? {
        let home = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        guard let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]) else { return nil }
        return values.volumeAvailableCapacityForImportantUsage
    }

    // MARK: - Session Control

    func startARSession() {
        guard ARWorldTrackingConfiguration.isSupported else {
            errorMessage = "ARWorldTracking not supported on this device"
            return
        }

        // Require LiDAR - without sceneDepth every frame is silently dropped
        guard ARWorldTrackingConfiguration.supportsFrameSemantics([.sceneDepth, .smoothedSceneDepth]) else {
            errorMessage = "LiDAR depth sensor not available on this device"
            return
        }

        let config = ARWorldTrackingConfiguration()

        // Core requirement: LiDAR depth maps
        config.frameSemantics = [.sceneDepth, .smoothedSceneDepth]

        // Scene reconstruction improves tracking on featureless surfaces (teeth)
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) {
            config.sceneReconstruction = .meshWithClassification
        }

        // Select highest-resolution video format available on this device
        let bestFormat = ARWorldTrackingConfiguration.supportedVideoFormats
            .filter { $0.captureDeviceType == .builtInWideAngleCamera }
            .sorted { lhs, rhs in
                lhs.imageResolution.width * lhs.imageResolution.height >
                rhs.imageResolution.width * rhs.imageResolution.height
            }
            .first

        if let format = bestFormat {
            config.videoFormat = format
        }

        session.run(config, options: [.resetTracking, .removeExistingAnchors])
        isSessionRunning = true
    }

    func pauseARSession() {
        session.pause()
        isSessionRunning = false
    }

    // MARK: - Capture Control

    func beginCapture() {
        // Guard against double-tap
        guard phase == .idle else { return }

        // Check available storage before starting
        if let available = availableStorageBytes(), available < minimumStorageBytes {
            let mbAvailable = available / 1_048_576
            errorMessage = "Low storage: \(mbAvailable) MB free. Need at least 1 GB for a full capture."
            return
        }

        haptic.impactOccurred()

        // Delete any previous discarded session directory still on disk
        deleteSessionDirectory(sessionDirectory)

        // Create fresh directory for this session
        guard let dir = createSessionDirectory() else { return }
        sessionDirectory = dir
        exportedDirectoryURL = nil
        capturedFrames = []
        failedFrameIndices = []
        frameCount = 0
        writeErrors = 0
        lastCaptureTimestamp = 0
        captureSessionID = UUID()
        phase = .pass1
    }

    func advancePass() {
        haptic.impactOccurred()
        switch phase {
        case .pass1: phase = .pass2
        case .pass2: phase = .pass3
        case .pass3: phase = .pass4
        case .pass4: finishCapture()
        default: break
        }
    }

    func finishCapture() {
        haptic.impactOccurred(intensity: 1.0)
        phase = .complete
        pauseARSession()
    }

    /// Called when user discards a capture. Cleans up the session directory.
    func discardCapture() {
        let dirToDelete = sessionDirectory
        sessionDirectory = nil
        capturedFrames = []
        failedFrameIndices = []
        frameCount = 0
        writeErrors = 0
        phase = .idle

        // Delete discarded files in background to avoid blocking UI
        Task.detached(priority: .utility) {
            if let dir = dirToDelete {
                try? FileManager.default.removeItem(at: dir)
            }
        }

        startARSession()
    }

    // MARK: - Export

    func exportNerfstudioDataset() async {
        // Guard against concurrent export
        guard phase == .complete else { return }

        phase = .exporting
        guard let dir = sessionDirectory else {
            errorMessage = "No session directory available"
            phase = .complete
            return
        }

        // Filter out frames that had write failures
        let validFrames = capturedFrames.filter { !failedFrameIndices.contains($0.index) }

        do {
            try await Task.detached(priority: .userInitiated) {
                let exporter = NerfstudioExporter(directory: dir, frames: validFrames)
                try exporter.writeTransformsJSON()
            }.value
            exportedDirectoryURL = dir
            phase = .complete
        } catch {
            errorMessage = "Export failed: \(error.localizedDescription)"
            exportedDirectoryURL = nil
            phase = .complete
        }
    }

    // MARK: - Pixel Data Preparation (on MainActor, before crossing actor boundary)

    /// Encodes the pixel buffer to JPEG Data using CIContext (thread-safe, no UIImage).
    /// Called on @MainActor to avoid passing CVPixelBuffer across actor boundaries.
    private func encodeJPEG(from pixelBuffer: CVPixelBuffer) -> Data? {
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        return ciContext.jpegRepresentation(
            of: ciImage,
            colorSpace: colorSpace,
            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.95]
        )
    }

    /// Copies depth map pixels to a Data blob with DV1 magic header.
    /// Called on @MainActor to avoid passing CVPixelBuffer across actor boundaries.
    private func encodeDepth(from depthMap: CVPixelBuffer) -> Data? {
        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }

        let w        = CVPixelBufferGetWidth(depthMap)
        let h        = CVPixelBufferGetHeight(depthMap)
        let stride   = CVPixelBufferGetBytesPerRow(depthMap)
        let rowBytes = w * MemoryLayout<Float32>.size
        guard let base = CVPixelBufferGetBaseAddress(depthMap) else { return nil }

        // Magic bytes: "DV1\0" as raw byte array (endian-safe)
        var data = Data([0x44, 0x56, 0x31, 0x00])

        // Header: width, height as Int32 little-endian
        var wLE = Int32(w).littleEndian
        var hLE = Int32(h).littleEndian
        data.append(Data(bytes: &wLE, count: 4))
        data.append(Data(bytes: &hLE, count: 4))

        // Pixel data: Float32 depth values in meters
        if stride == rowBytes {
            data.append(Data(bytes: base, count: rowBytes * h))
        } else {
            for row in 0..<h {
                let rowPtr = base.advanced(by: row * stride)
                data.append(Data(bytes: rowPtr, count: rowBytes))
            }
        }

        return data
    }

    // MARK: - Transform Conversion
    //
    // ARKit convention:   camera looks down -Z, Y up (right-handed)
    // OpenCV/Nerfstudio:  camera looks down +Z, Y down
    //
    // To convert: post-multiply by flipYZ to rotate the camera's local axes.
    // This is the standard conversion used in Nerfstudio's ARKit data parser.

    private func toNerfstudioTransform(_ arkitCameraToWorld: simd_float4x4) -> simd_float4x4 {
        let flipYZ = simd_float4x4(columns: (
            simd_float4( 1,  0,  0, 0),
            simd_float4( 0, -1,  0, 0),
            simd_float4( 0,  0, -1, 0),
            simd_float4( 0,  0,  0, 1)
        ))
        return arkitCameraToWorld * flipYZ
    }

    private func extractIntrinsics(camera: ARCamera, pixelBuffer: CVPixelBuffer) -> CameraIntrinsics {
        let k = camera.intrinsics
        let nativeW = Float(camera.imageResolution.width)
        let nativeH = Float(camera.imageResolution.height)
        let capW = Float(CVPixelBufferGetWidth(pixelBuffer))
        let capH = Float(CVPixelBufferGetHeight(pixelBuffer))

        // Debug assertion: verify capturedImage matches imageResolution
        assert(
            abs(capW - nativeW) < 1.0 && abs(capH - nativeH) < 1.0,
            "capturedImage resolution (\(capW)x\(capH)) differs from imageResolution (\(nativeW)x\(nativeH))"
        )

        return CameraIntrinsics(
            fx: k[0][0] * (capW / nativeW),
            fy: k[1][1] * (capH / nativeH),
            cx: k[2][0] * (capW / nativeW),
            cy: k[2][1] * (capH / nativeH),
            width: Int(capW),
            height: Int(capH)
        )
    }

    private func trackingQuality(from state: ARCamera.TrackingState) -> CapturedFrame.TrackingQuality {
        switch state {
        case .normal:           return .normal
        case .limited:          return .limited
        case .notAvailable:     return .notAvailable
        @unknown default:       return .notAvailable
        }
    }
}

// MARK: - ARSessionDelegate

extension CaptureManager: ARSessionDelegate {

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        // Retain the entire ARFrame to guarantee pixel buffer lifetime
        let capturedFrame = frame

        Task { @MainActor [weak self] in
            guard let self else { return }

            let camera = capturedFrame.camera
            let now = capturedFrame.timestamp

            // Coalesce tracking state updates to ~4/sec (not 30-60/sec)
            if now - self.lastTrackingStateUpdate >= self.trackingUpdateInterval {
                self.lastTrackingStateUpdate = now
                self.updateTrackingState(from: camera.trackingState)
            }

            // Only capture during active pass phases
            guard self.phase.isActivePass else { return }
            guard self.frameCount < self.maxFrames else {
                self.finishCapture()
                return
            }

            // Throttle to targetFPS
            let interval = 1.0 / self.targetFPS
            guard now - self.lastCaptureTimestamp >= interval else { return }
            self.lastCaptureTimestamp = now

            // Require normal tracking for a clean NeRF dataset
            guard case .normal = camera.trackingState else { return }

            // Prefer smoothed depth (temporally filtered - better for close range)
            guard let depthData = capturedFrame.smoothedSceneDepth ?? capturedFrame.sceneDepth else { return }

            guard let sessionDir = self.sessionDirectory else { return }

            let idx = self.frameCount
            let imgName   = String(format: "frame_%06d.jpg",   idx)
            let depthName = String(format: "frame_%06d.depth", idx)
            let imgPath   = "images/\(imgName)"
            let depthPath = "depth/\(depthName)"

            let pixelBuffer = capturedFrame.capturedImage
            let nerfTransform = self.toNerfstudioTransform(camera.transform)
            let intr = self.extractIntrinsics(camera: camera, pixelBuffer: pixelBuffer)
            let quality = self.trackingQuality(from: camera.trackingState)

            // Encode pixel data NOW on the MainActor — produces pure Data values
            // that are Sendable-safe. No CVPixelBuffer crosses actor boundaries.
            // CIContext.jpegRepresentation is thread-safe (no UIImage involved).
            guard let jpegData = self.encodeJPEG(from: pixelBuffer) else { return }
            guard let depthBinaryData = self.encodeDepth(from: depthData.depthMap) else { return }

            let imgURL   = sessionDir.appendingPathComponent(imgPath)
            let depthURL = sessionDir.appendingPathComponent(depthPath)

            // Record frame metadata and increment counter
            self.frameCount += 1
            self.capturedFrames.append(CapturedFrame(
                index: idx,
                timestamp: now,
                imagePath: imgPath,
                depthPath: depthPath,
                transform: nerfTransform,
                intrinsics: intr,
                trackingQuality: quality
            ))

            // Snapshot the session ID so we can detect if a discard happened mid-write
            let mySessionID = self.captureSessionID

            // Write prepared Data to disk asynchronously (no CVPixelBuffer involved)
            let prepared = PreparedFrameData(
                jpegData: jpegData,
                depthData: depthBinaryData,
                imageURL: imgURL,
                depthURL: depthURL
            )

            do {
                try await self.fileWriter.writePrepared(prepared)
            } catch {
                // Only record failure if this is still the same capture session
                if self.captureSessionID == mySessionID {
                    self.failedFrameIndices.insert(idx)
                    self.writeErrors += 1
                    if self.writeErrors >= self.maxWriteErrors {
                        self.errorMessage = "Too many write failures (\(self.writeErrors)). Check storage space."
                        self.finishCapture()
                    }
                }
            }
        }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        Task { @MainActor [weak self] in
            self?.errorMessage = error.localizedDescription
        }
    }

    nonisolated func sessionWasInterrupted(_ session: ARSession) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.trackingState = "Interrupted"
            if self.phase.isActivePass {
                self.errorMessage = "Session interrupted (phone call, Siri, etc). Tracking may need to recover."
            }
        }
    }

    nonisolated func sessionInterruptionEnded(_ session: ARSession) {
        Task { @MainActor [weak self] in
            self?.trackingState = "Recovering..."
        }
    }

    // MARK: - Tracking State Helper

    private func updateTrackingState(from state: ARCamera.TrackingState) {
        switch state {
        case .normal:                       trackingState = "Tracking OK"
        case .limited(let reason):
            switch reason {
            case .initializing:             trackingState = "Initializing..."
            case .relocalizing:             trackingState = "Relocalizing..."
            case .excessiveMotion:          trackingState = "Move slower"
            case .insufficientFeatures:     trackingState = "Need more texture"
            @unknown default:               trackingState = "Limited"
            }
        case .notAvailable:                 trackingState = "Not available"
        @unknown default:                   trackingState = "Unknown"
        }
    }
}

// MARK: - FileWriter (background actor — only receives Sendable Data values)

actor FileWriter {

    enum WriteError: LocalizedError {
        case diskWriteFailed(Error)

        var errorDescription: String? {
            switch self {
            case .diskWriteFailed(let e): return "Disk write failed: \(e.localizedDescription)"
            }
        }
    }

    /// Writes pre-encoded JPEG and depth Data to disk.
    /// All inputs are pure value types (Data, URL) — no CVPixelBuffer, no UIImage.
    func writePrepared(_ frame: PreparedFrameData) throws {
        do {
            try frame.jpegData.write(to: frame.imageURL)
        } catch {
            throw WriteError.diskWriteFailed(error)
        }
        do {
            try frame.depthData.write(to: frame.depthURL)
        } catch {
            // Clean up the image file if depth write fails
            try? FileManager.default.removeItem(at: frame.imageURL)
            throw WriteError.diskWriteFailed(error)
        }
    }
}
