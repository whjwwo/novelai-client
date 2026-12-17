#!/usr/bin/env python3
"""Decode native-blobs (xz+base64 chunks) into build_app jniLibs/assets.

Binaries (RealSR engine + models from Xie's own APK) cannot be pushed as
binary through the GitHub connector, so they are stored as text chunks and
restored here during CI. Verifies sha256 per file against manifest.json.
Usage: python3 tools/decode_native_blobs.py [build_app_dir]
"""
import base64, hashlib, json, lzma, pathlib, sys

root = pathlib.Path(__file__).resolve().parent.parent
out = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else root / "build_app"
manifest = json.loads((root / "native-blobs" / "manifest.json").read_text())
b64 = "".join(
    p.read_text().replace("\n", "")
    for p in sorted((root / "native-blobs").glob("blob-*.b64"))
)
raw = lzma.decompress(base64.b64decode(b64))
for entry in manifest:
    data = raw[entry["offset"]:entry["offset"] + entry["size"]]
    digest = hashlib.sha256(data).hexdigest()
    if digest != entry["sha256"]:
        sys.exit(f"sha256 mismatch: {entry['target']}")
    dest = out / entry["target"]
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_bytes(data)
    print("restored", entry["target"], entry["size"])
print("native blobs OK:", len(manifest), "files")
