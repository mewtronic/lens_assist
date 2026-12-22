#!/usr/bin/env bash
# Fetches the speaker-separation models (pyannote, compiled for Core ML by Argmax, CC BY 4.0) that Buddy
# ships inside the app, so meetings never depend on a download. Only the variants iOS 18 uses (~11 MB).
set -euo pipefail
cd "$(dirname "$0")/.."
DEST=SpeakerModels/speakerkit
REPO=argmaxinc/speakerkit-coreml
PREFIXES="speaker_segmenter/pyannote-v3/W8A16/ speaker_embedder/pyannote-v3/W8A16/ speaker_clusterer/pyannote-v4/W32A32/"

LIST=$(curl -fsS -m 60 "https://huggingface.co/api/models/$REPO/tree/main?recursive=1" | python3 -c '
import json, sys
prefixes = sys.argv[1].split()
for f in json.load(sys.stdin):
    if f["type"] == "file" and any(f["path"].startswith(p) for p in prefixes) and ".mlmodelc/" in f["path"]:
        print(f["path"], f.get("size", 0))' "$PREFIXES")
[ -n "$LIST" ] || { echo "No speaker models listed by $REPO"; exit 1; }

echo "$LIST" | while read -r path size; do
  out="$DEST/$path"
  if [ -f "$out" ] && [ "$(wc -c < "$out" | tr -d ' ')" = "$size" ]; then continue; fi
  mkdir -p "$(dirname "$out")"
  curl -fsSL -m 300 -o "$out.part" "https://huggingface.co/$REPO/resolve/main/$path"
  [ "$(wc -c < "$out.part" | tr -d ' ')" = "$size" ] || { echo "Size mismatch: $path"; exit 1; }
  mv "$out.part" "$out"
done
for m in speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder \
         speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor speaker_clusterer/pyannote-v4/W32A32/PldaProjector; do
  [ -f "$DEST/$m.mlmodelc/coremldata.bin" ] || { echo "Missing $m.mlmodelc"; exit 1; }
done
echo "Speaker models ready: $(du -sh "$DEST" | cut -f1)"
