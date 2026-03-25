import Foundation
import simd

// MARK: - Nerfstudio transforms.json exporter
//
// Output format documentation: https://docs.nerf.studio/quickstart/custom_dataset.html
//
// This exporter outputs:
//   transforms.json       - camera intrinsics + per-frame poses and file paths
//
// On your PC, run:
//   ns-train nerfacto \
//     --data <session_dir> \
//     --output-dir C:\dental_poc\outputs \
//     --max-num-iterations 30000 \
//     --pipeline.model.use_depth_loss True

struct NerfstudioExporter {

    let directory: URL
    let frames: [CapturedFrame]

    // MARK: - Main export

    func writeTransformsJSON() throws {
        guard !frames.isEmpty else {
            throw ExportError.noFrames
        }

        var root: [String: Any] = [
            "camera_model": "OPENCV",          // Standard pinhole model
            "depth_unit_scale_factor": 1.0,    // Depth values are in meters
            // NOTE: depth_file_type is intentionally omitted. Nerfstudio will load
            // .depth files via its default path-based loader. A custom dataparser
            // (dv1_dataparser.py) is needed to handle the DV1 magic header — see SETUP.md.
        ]

        // Per-frame entries with individual intrinsics.
        // ARKit can recalibrate intrinsics during a session (especially across
        // orientation changes or long captures), so we store per-frame values
        // rather than using a single global set from frame 0.
        root["frames"] = frames.map { frame -> [String: Any] in
            var entry: [String: Any] = [
                "file_path":       frame.imagePath,
                "depth_file_path": frame.depthPath,
                "transform_matrix": matrixToArray(frame.transform),
                // Per-frame intrinsics (Nerfstudio uses these when present)
                "fl_x": frame.intrinsics.fx,
                "fl_y": frame.intrinsics.fy,
                "cx":   frame.intrinsics.cx,
                "cy":   frame.intrinsics.cy,
                "w":    frame.intrinsics.width,
                "h":    frame.intrinsics.height,
            ]
            // Annotate tracking quality so you can filter bad frames in post
            entry["tracking_quality"] = frame.trackingQuality.rawValue
            return entry
        }

        let json = try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys]
        )
        let outputURL = directory.appendingPathComponent("transforms.json")
        try json.write(to: outputURL)
    }

    // MARK: - Transform matrix serialization
    //
    // Nerfstudio expects a 4x4 row-major nested array.
    // simd_float4x4 is stored column-major, so we transpose during serialization.

    private func matrixToArray(_ m: simd_float4x4) -> [[Double]] {
        // m.columns.N is the Nth column vector
        // We output row-major: row[i] = [col0[i], col1[i], col2[i], col3[i]]
        return (0..<4).map { row in
            (0..<4).map { col in
                Double(m[col][row])  // m[column][row] in simd convention
            }
        }
    }

    // MARK: - Error

    enum ExportError: LocalizedError {
        case noFrames

        var errorDescription: String? {
            switch self {
            case .noFrames: return "No frames captured"
            }
        }
    }
}

// MARK: - Depth file format reference
//
// Binary format (little-endian):
//   Bytes 0-3:   Magic "DV1\0" (0x44 0x56 0x31 0x00)
//   Bytes 4-7:   Int32 width
//   Bytes 8-11:  Int32 height
//   Bytes 12+:   Float32[height * width] depth values in meters
//
// Python reader:
//
//   import numpy as np
//
//   def read_dv1_depth(path):
//       with open(path, "rb") as f:
//           magic = f.read(4)
//           assert magic == b"DV1\x00", f"Not a DV1 depth file: {magic}"
//           w = np.frombuffer(f.read(4), dtype=np.int32)[0]
//           h = np.frombuffer(f.read(4), dtype=np.int32)[0]
//           depth = np.frombuffer(f.read(), dtype=np.float32).reshape(h, w)
//       return depth  # depth[y, x] = meters from camera
