"""Run the trained FoodClassifier (Core ML) on every saved crop: top-3 with confidence."""
import sys, glob, os, coremltools as ct
from PIL import Image
m = ct.models.MLModel(sys.argv[1], compute_units=ct.ComputeUnit.CPU_ONLY)
for f in sorted(glob.glob("crops/*.jpg")):
    im = Image.open(f).convert("RGB")
    w, h = im.size; s = min(w, h); im = im.crop(((w - s) // 2, (h - s) // 2, (w - s) // 2 + s, (h - s) // 2 + s)).resize((224, 224))
    out = m.predict({"image": im})
    probs = next(v for v in out.values() if isinstance(v, dict))
    top = sorted(probs.items(), key=lambda kv: -kv[1])[:3]
    print(os.path.basename(f), " ".join(f"{k}:{v:.2f}" for k, v in top))
