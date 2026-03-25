#!/usr/bin/env python3
"""Prepare a DV1 Capture session for Nerfstudio training.

Converts DV1 binary depth files (.depth) to NumPy (.npy) format
and updates transforms.json so Nerfstudio can load them natively.

Usage:
    python prepare_dataset.py <session_folder>

Then train:
    ns-train nerfacto \\
      --data <session_folder> \\
      --pipeline.model.use_depth_loss True
"""

import json
import sys
from pathlib import Path

import numpy as np


def read_dv1_depth(path: Path) -> np.ndarray:
    """Read a DV1 binary depth file.

    Format (little-endian):
        Bytes 0-3:   Magic "DV1\\0" (0x44 0x56 0x31 0x00)
        Bytes 4-7:   Int32 width
        Bytes 8-11:  Int32 height
        Bytes 12+:   Float32[height * width] depth in meters
    """
    with open(path, "rb") as f:
        magic = f.read(4)
        if magic != b"DV1\x00":
            raise ValueError(f"Not a DV1 depth file: {path} (magic: {magic!r})")
        w = int(np.frombuffer(f.read(4), dtype="<i4")[0])
        h = int(np.frombuffer(f.read(4), dtype="<i4")[0])
        depth = np.frombuffer(f.read(), dtype="<f4").reshape(h, w)
    return depth


def main() -> None:
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} <session_folder>")
        sys.exit(1)

    session_dir = Path(sys.argv[1])
    transforms_path = session_dir / "transforms.json"

    if not transforms_path.exists():
        print(f"Error: {transforms_path} not found")
        sys.exit(1)

    with open(transforms_path) as f:
        transforms = json.load(f)

    converted = 0
    skipped = 0

    for frame in transforms.get("frames", []):
        depth_rel = frame.get("depth_file_path", "")
        if not depth_rel or not depth_rel.endswith(".depth"):
            continue

        src = session_dir / depth_rel
        if not src.exists():
            print(f"  Warning: {src} not found, skipping")
            skipped += 1
            continue

        # Read DV1 binary depth
        depth = read_dv1_depth(src)

        # Save as .npy (Nerfstudio loads these natively)
        npy_rel = depth_rel.replace(".depth", ".npy")
        dst = session_dir / npy_rel
        np.save(dst, depth)

        # Update transforms.json to point to .npy
        frame["depth_file_path"] = npy_rel
        converted += 1

    # Write updated transforms.json
    with open(transforms_path, "w") as f:
        json.dump(transforms, f, indent=2)

    print(f"Converted {converted} depth files (.depth -> .npy)")
    if skipped:
        print(f"Skipped {skipped} missing files")
    print(f"Updated {transforms_path}")
    print()
    print("Ready for training:")
    print(f'  ns-train nerfacto --data "{session_dir}" \\')
    print("    --pipeline.model.use_depth_loss True")


if __name__ == "__main__":
    main()
