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

# 第四阶段：应用图标 PNG 与水苍玉看板娘素材同样以 *-blobs 分块存放
# （连接器不能直推二进制），在此一并还原到 build_app。
for blob_name in ("icon-blobs", "mascot-blobs"):
    blob_dir = root / blob_name
    if not blob_dir.exists():
        continue
    bmanifest = json.loads((blob_dir / "manifest.json").read_text())
    bb64 = "".join(
        p.read_text().replace("\n", "")
        for p in sorted(blob_dir.glob("blob-*.b64"))
    )
    braw = lzma.decompress(base64.b64decode(bb64))
    for entry in bmanifest:
        data = braw[entry["offset"]:entry["offset"] + entry["size"]]
        if hashlib.sha256(data).hexdigest() != entry["sha256"]:
            sys.exit(f"{blob_name} sha256 mismatch: {entry['target']}")
        dest = out / entry["target"]
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(data)
        print("restored", blob_name, entry["target"], entry["size"])
    print(blob_name, "OK:", len(bmanifest), "files")
