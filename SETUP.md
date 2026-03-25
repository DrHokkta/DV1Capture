# DV1 Capture — Setup & Build Guide

iPhone 13 Pro Max capture app for DV1 dental scanning pipeline.
Outputs Nerfstudio-native dataset (images + raw LiDAR depth maps + camera poses).

---

## Why this beats Scaniverse for DV1

| Feature | Scaniverse | DV1 Capture |
|---|---|---|
| Raw 32-bit LiDAR depth per frame | No (bakes to mesh) | Yes |
| Nerfstudio transforms.json output | No (requires conversion) | Yes (exact ARKit intrinsics) |
| Depth supervision for NeRF training | No | Yes (`--use_depth_loss True`) |
| Reconstruction hardware | Phone / cheap cloud | Your RTX 4080 SUPER |
| Dental arc guidance UI | No | Yes (3-arc protocol built in) |

---

## Build (Windows — no Mac needed)

### Step 1: Push to GitHub

```bash
cd C:\Users\Phara\DV1Capture
git init
git add .
git commit -m "Initial DV1Capture app"
git remote add origin https://github.com/YOUR_USERNAME/DV1Capture.git
git push -u origin main
```

### Step 2: GitHub Actions builds the IPA

- Go to your repo → **Actions** tab → **Build iOS IPA** → **Run workflow**
- Wait ~10 minutes for the macOS runner to build
- Download `DV1Capture-IPA` from the Artifacts section

### Step 3: Install on your iPhone 13 Pro Max (free)

1. Install **AltStore** on your iPhone: https://altstore.io
   - Requires AltServer running on your PC (free download, Windows supported)
   - Connect iPhone via USB, open AltServer, install AltStore to phone
2. In AltStore on phone: **+** → pick the downloaded `.ipa` file
3. App installs. Re-sign every 7 days (AltStore does this automatically if connected).

> **Paid Apple Developer account ($99/yr)?**
> Add cert + provisioning profile as GitHub Secrets and remove
> `CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO` from the build step.

---

## Using the App — Extraoral Stone Model Protocol

**Setup:**
- Place stone model on a flat table with neutral background
- Use a ring light or diffuse overhead light — no direct harsh shadows
- Keep ~20–30cm from the model throughout capture
- Tap and hold on the stone model to lock AE/AF before each pass

**Capture:**
1. Launch DV1 Capture on iPhone
2. Tap **Start Capture**
3. **Pass 1 (Level)**: Orbit the model at eye level — full 360° circle, slow (~10 sec)
4. Tap **Pass 2**: Orbit again angling 30° downward — full circle
5. Tap **Pass 3**: Orbit again at 60° down — you can now see the occlusal surface
6. Tap **Pass 4 (Top)**: Hover directly above, slowly pan across the occlusal face
7. Tap **Finish** → app writes `transforms.json`
8. Tap **Share Folder** → AirDrop to PC or save to Files → OneDrive

**Total capture time:** ~40–50 seconds. ~500 frames at 15fps.

---

## PC Reconstruction (RTX 4080 SUPER)

Transfer the session folder to `C:\dental_poc\captures\` then:

```bash
# Skip ns-process-data — we already have camera poses from ARKit
# Go directly to training with depth supervision

ns-train nerfacto \
  --data "C:\dental_poc\captures\dv1_1234567890" \
  --output-dir "C:\dental_poc\outputs" \
  --max-num-iterations 30000 \
  --pipeline.model.use_depth_loss True
```

The `use_depth_loss` flag uses our raw LiDAR `.depth` files as geometry constraints
during training — this is the key accuracy advantage over Scaniverse's workflow.
`depth_unit_scale_factor` is now embedded in `transforms.json` (no CLI flag needed).

---

## Session folder structure

```
dv1_1234567890/
├── images/
│   ├── frame_000001.jpg    ← 4K RGB, JPEG 95%
│   └── ...
├── depth/
│   ├── frame_000001.depth  ← DV1 binary: [magic "DV1\0"][Int32 w][Int32 h][Float32*w*h]
│   └── ...
└── transforms.json         ← Nerfstudio format: intrinsics + per-frame poses
```

### Reading .depth files in Python

```python
import numpy as np

def read_dv1_depth(path):
    with open(path, "rb") as f:
        magic = f.read(4)
        assert magic == b"DV1\x00", f"Not a DV1 depth file: {magic}"
        w = np.frombuffer(f.read(4), dtype=np.int32)[0]
        h = np.frombuffer(f.read(4), dtype=np.int32)[0]
        depth = np.frombuffer(f.read(), dtype=np.float32).reshape(h, w)
    return depth  # depth[y, x] = meters from camera
```

---

## Design Decision (to implement)

**When ARKit loses tracking mid-arc, the app currently skips that frame.**
See `CaptureManager.swift` — the `guard case .normal = camera.trackingState` line.
Alternative: capture the frame but tag it `tracking_quality: "limited"` in transforms.json,
letting you filter it in post on the PC rather than discarding during capture.
