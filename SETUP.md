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
| Dental arc guidance UI | No | Yes (4-pass orbital protocol built in) |

---

## Build (Windows — no Mac needed)

### Step 1: Get the IPA from GitHub Actions

The repo is live at: https://github.com/DrHokkta/DV1Capture

- Go to **Actions** tab → **Build iOS IPA** → **Run workflow** (or push to master)
- Wait ~10 minutes for the macOS runner to build
- Download `DV1Capture-IPA` from the Artifacts section

### Step 2: Install on your iPhone 13 Pro Max (free)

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
2. Tap **Start Capture** (haptic confirms start)
3. **Pass 1 (Level)**: Orbit the model at eye level — full 360° circle, slow (~10 sec)
4. Tap **Pass 2**: Orbit again angling 30° downward — full circle
5. Tap **Pass 3**: Orbit again at 60° down — you can now see the occlusal surface
6. Tap **Pass 4 (Top)**: Hover directly above, slowly pan across the occlusal face
7. Tap **Finish** → app writes `transforms.json`
8. Tap **Share Folder** → shares as `.zip` via AirDrop, OneDrive, Files, etc.

**Total capture time:** ~40–50 seconds. ~500 frames at 15fps.

---

## PC Reconstruction (RTX 4080 SUPER)

### Step 1: Transfer & prepare dataset

Transfer the `.zip` from your phone and unzip to `C:\dental_poc\captures\`:

```bash
# Convert DV1 binary depth files to .npy format that Nerfstudio reads natively
python tools/prepare_dataset.py "C:\dental_poc\captures\dv1_1234567890"
```

This converts `.depth` → `.npy` and updates `transforms.json` automatically.

### Step 2: Train with depth supervision

```bash
ns-train nerfacto \
  --data "C:\dental_poc\captures\dv1_1234567890" \
  --output-dir "C:\dental_poc\outputs" \
  --max-num-iterations 30000 \
  --pipeline.model.use_depth_loss True
```

The `use_depth_loss` flag uses our raw LiDAR depth as geometry constraints during
training — this is the key accuracy advantage over Scaniverse's workflow.
`depth_unit_scale_factor` is embedded in `transforms.json` (no CLI flag needed).

---

## Session folder structure

```
dv1_1234567890/
├── images/
│   ├── frame_000001.jpg    ← 4K RGB, JPEG 95%
│   └── ...
├── depth/
│   ├── frame_000001.depth  ← DV1 binary (raw capture)
│   ├── frame_000001.npy    ← NumPy float32 (after prepare_dataset.py)
│   └── ...
└── transforms.json         ← Nerfstudio format: intrinsics + per-frame poses
```

### DV1 depth binary format

```
Bytes 0-3:   Magic "DV1\0" (0x44 0x56 0x31 0x00)
Bytes 4-7:   Int32 LE width  (typically 256 — LiDAR native resolution)
Bytes 8-11:  Int32 LE height (typically 192)
Bytes 12+:   Float32[h * w]  depth values in meters
```

> **Note:** LiDAR depth (256x192) is lower resolution than RGB (up to 4032x3024).
> Nerfstudio handles this mismatch — it samples rays from RGB resolution and interpolates
> depth supervision at the corresponding coordinates.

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

## Notes

- **Storage:** A full 600-frame session uses ~540 MB (4K JPEG + depth). The app checks
  for 1 GB free space before starting and warns if storage is low.
- **Interruptions:** Phone calls or Siri during capture trigger a warning. Tracking
  recovers automatically but you may want to restart the pass for clean data.
- **Tracking:** Frames are only captured during `normal` tracking state. Limited-tracking
  frames are silently skipped to keep the dataset clean for NeRF training.
- **App Icon:** Replace `Sources/Assets.xcassets/AppIcon.appiconset/AppIcon.png` with a
  1024x1024 PNG to set your custom app icon.
