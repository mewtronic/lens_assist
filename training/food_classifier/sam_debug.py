"""For one photo, print every grid point's 3 SAM masks: score, stability, area %, image edges touched."""
import sys, numpy as np, coremltools as ct
from PIL import Image
d, path = sys.argv[1], sys.argv[2]
CU = ct.ComputeUnit.CPU_ONLY
enc, pro, dec = (ct.models.MLModel(f"{d}/SAM2_1Tiny{n}FLOAT16.mlpackage", compute_units=CU) for n in ("ImageEncoder", "PromptEncoder", "MaskDecoder"))
img = Image.open(path).convert("RGB")
e = enc.predict({"image": img.resize((1024, 1024))})
n = int(sys.argv[3]) if len(sys.argv) > 3 else 6
for gy in range(n):
    for gx in range(n):
        px, py = 0.08 + 0.84 * (gx + 0.5) / n, 0.08 + 0.84 * (gy + 0.5) / n
        p = pro.predict({"points": np.array([[[px * 1024, py * 1024]]], np.float32), "labels": np.array([[1]], np.int32)})
        o = dec.predict({"image_embedding": e["image_embedding"], "sparse_embedding": p["sparse_embeddings"],
                         "dense_embedding": p["dense_embeddings"], "feats_s0": e["feats_s0"], "feats_s1": e["feats_s1"]})
        row = []
        for k in range(3):
            lg = o["low_res_masks"][0, k]; m = lg > 0
            st = (lg > 1).sum() / max(1, (lg > -1).sum())
            edges = int(m[0].any()) + int(m[-1].any()) + int(m[:, 0].any()) + int(m[:, -1].any())
            row.append(f"{o['scores'].reshape(-1)[k]:.2f}/{st:.2f}/{100 * m.mean():.1f}%/e{edges}")
        print(f"({px:.2f},{py:.2f})", "  ".join(row))
