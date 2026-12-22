#!/usr/bin/env bash
# On-phone food models, compiled for the app bundle (Bundle: FoodModels/*.mlmodelc):
# - SAM 2.1 tiny from apple/coreml-sam2.1-tiny (Apache-2.0), downloaded here;
# - MobileCLIP-S2 image encoder from apple/coreml-mobileclip, for the ~3,000-dish matcher;
# - FoodClassifier.mlpackage, trained by training/food_classifier (put it in ios/FoodModels/ first).
# Missing pieces are skipped; the app then falls back to the vision-language model for food photos.
set -euo pipefail
cd "$(dirname "$0")/.."
SRC=FoodModels; OUT=FoodModelsCompiled/FoodModels
mkdir -p "$SRC" "$OUT"
REPO=apple/coreml-sam2.1-tiny
curl -fsS -m 60 "https://huggingface.co/api/models/$REPO/tree/main?recursive=1" | python3 -c '
import json, sys
for f in json.load(sys.stdin):
    if f["type"] == "file" and ".mlpackage/" in f["path"]:
        print(f["path"], f.get("size", 0))' | while read -r path size; do
  out="$SRC/$path"
  if [ -f "$out" ] && [ "$(wc -c < "$out" | tr -d ' ')" = "$size" ]; then continue; fi
  mkdir -p "$(dirname "$out")"
  curl -fsSL -m 600 -o "$out.part" "https://huggingface.co/$REPO/resolve/main/$path" && mv "$out.part" "$out"
done
# MobileCLIP-S2 image encoder for the ~3,000-dish matcher (apple/coreml-mobileclip, Apple sample-code licence).
MC=apple/coreml-mobileclip
curl -fsS -m 60 "https://huggingface.co/api/models/$MC/tree/main?recursive=1" | python3 -c '
import json, sys
for f in json.load(sys.stdin):
    if f["type"] == "file" and f["path"].startswith("mobileclip_s2_image.mlpackage/"):
        print(f["path"], f.get("size", 0))' | while read -r path size; do
  out="$SRC/MobileCLIPImageS2.mlpackage/${path#mobileclip_s2_image.mlpackage/}"
  if [ -f "$out" ] && [ "$(wc -c < "$out" | tr -d ' ')" = "$size" ]; then continue; fi
  mkdir -p "$(dirname "$out")"
  curl -fsSL -m 600 -o "$out.part" "https://huggingface.co/$MC/resolve/main/$path" && mv "$out.part" "$out"
done
for pkg in "$SRC"/*.mlpackage; do
  [ -e "$pkg" ] || continue
  name=$(basename "$pkg" .mlpackage)
  if [ ! -d "$OUT/$name.mlmodelc" ] || [ "$pkg" -nt "$OUT/$name.mlmodelc" ]; then
    rm -rf "$OUT/$name.mlmodelc"
    xcrun coremlcompiler compile "$pkg" "$OUT" > /dev/null
  fi
done
echo "Food models ready: $(ls "$OUT" | tr '\n' ' ')"
