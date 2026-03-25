import SwiftUI
import ARKit
import SceneKit

// Wraps ARSCNView so we can share the ARSession owned by CaptureManager.
// Using ARSCNView (not RealityKit ARView) because ARView manages its own session
// and doesn't let us inject an external one cleanly.

struct ARViewContainer: UIViewRepresentable {
    let captureManager: CaptureManager

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame: .zero)
        view.session = captureManager.session
        view.automaticallyUpdatesLighting = true
        view.showsStatistics = false

        // Use 2X MSAA instead of 4X — the AR preview is purely for framing reference.
        // 4X MSAA at native resolution (2796x1290 on iPhone 14 Pro Max) adds significant
        // GPU load that competes with the capture pipeline and file I/O.
        view.antialiasingMode = .multisampling2X

        // Clean view for demo - no debug overlays
        view.debugOptions = []

        return view
    }

    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}
