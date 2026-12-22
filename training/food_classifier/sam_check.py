"""Run the app's SAM 2.1 food-region pipeline (FoodVision.swift) in Python with Core ML on a Mac, save a crop of
every region it keeps (for the food gate and dish classifier checks) and an overlay per photo.
usage: sam_check.py MODEL_DIR photo.jpg [...]   (MODEL_DIR holds SAM2_1Tiny*.mlmodelc or .mlpackage)

Region rule (same as the app): every grid point gives SAM's 3 masks; near-identical masks (IoU >= 0.75) are
clustered; a cluster is kept when one mask is confident and stable (score >= 0.7, stability >= 0.8) or when at least
3 different points agree on it (textured food like noodles gets low SAM scores but recurs); clusters touching 3+
image edges are background (table, floor)."""
import sys, os, numpy as np, coremltools as ct
from PIL import Image, ImageDraw

d = sys.argv[1]
CU = ct.ComputeUnit.CPU_ONLY
def load(name):
    if os.path.isdir(f"{d}/{name}.mlmodelc"):
        return ct.models.CompiledMLModel(f"{d}/{name}.mlmodelc", compute_units=CU)
    return ct.models.MLModel(f"{d}/{name}.mlpackage", compute_units=CU)
enc, pro, dec = (load(f"SAM2_1Tiny{n}FLOAT16") for n in ("ImageEncoder", "PromptEncoder", "MaskDecoder"))
G, N = 256, 6
iou = lambda a, b: (a & b).sum() / max(1, (a | b).sum())

def regions(img):
    e = enc.predict({"image": img.resize((1024, 1024))})
    cands = []  # (score, stability, mask, point index)
    for gy in range(N):
        for gx in range(N):
            px, py = 0.08 + 0.84 * (gx + 0.5) / N, 0.08 + 0.84 * (gy + 0.5) / N
            p = pro.predict({"points": np.array([[[px * 1024, py * 1024]]], np.float32), "labels": np.array([[1]], np.int32)})
            o = dec.predict({"image_embedding": e["image_embedding"], "sparse_embedding": p["sparse_embeddings"],
                             "dense_embedding": p["dense_embeddings"], "feats_s0": e["feats_s0"], "feats_s1": e["feats_s1"]})
            for k in range(3):
                lg = o["low_res_masks"][0, k]; m = lg > 0; a = m.mean()
                st = (lg > 1).sum() / max(1, (lg > -1).sum())
                if 0.004 <= a <= 0.6 and st >= 0.7:
                    cands.append((float(o["scores"].reshape(-1)[k]), float(st), m, gy * N + gx))
    clusters = []  # dict(mask, score, stab, points)
    for s, st, m, pt in sorted(cands, key=lambda c: -c[0]):
        for c in clusters:
            if iou(c["mask"], m) >= 0.75:
                c["points"].add(pt); break
        else:
            clusters.append({"mask": m, "score": s, "stab": st, "points": {pt}})
    kept = []
    for c in clusters:
        m = c["mask"]; edges = int(m[0].any()) + int(m[-1].any()) + int(m[:, 0].any()) + int(m[:, -1].any())
        if edges >= 3: continue
        if (c["score"] >= 0.7 and c["stab"] >= 0.8) or len(c["points"]) >= 3:
            kept.append(c)
    kept.sort(key=lambda c: -(len(c["points"]) + c["score"]))
    return kept[:16]

for path in sys.argv[2:]:
    img = Image.open(path).convert("RGB"); img.thumbnail((1024, 1024)); W, H = img.size
    kept = regions(img)
    os.makedirs("crops", exist_ok=True); stem = os.path.splitext(os.path.basename(path))[0]
    for f in os.listdir("crops"):
        if f.startswith(stem): os.remove(f"crops/{f}")
    ov = np.array(img).astype(float)
    cols = [(0, 191, 165), (255, 152, 0), (233, 30, 99), (63, 81, 181), (139, 195, 74), (0, 150, 136), (255, 87, 34), (156, 39, 176)]
    out = []
    for i, c in enumerate(kept):
        m = c["mask"]; ys, xs = np.nonzero(m); x0, x1, y0, y1 = xs.min(), xs.max(), ys.min(), ys.max()
        pw, ph = (x1 - x0) * 0.12, (y1 - y0) * 0.12
        box = (max(0, (x0 - pw) * W / G), max(0, (y0 - ph) * H / G), min(W, (x1 + pw + 1) * W / G), min(H, (y1 + ph + 1) * H / G))
        name = f"{stem}_r{i:02d}_a{100 * m.mean():04.1f}_p{len(c['points'])}.jpg"
        img.crop(box).save(f"crops/{name}", quality=90)
        mm = np.array(Image.fromarray(m.astype(np.uint8) * 255).resize((W, H))) > 127
        ov[mm] = ov[mm] * 0.55 + np.array(cols[i % 8]) * 0.45
        out.append(f"r{i:02d}:{100 * m.mean():.1f}%/p{len(c['points'])}/s{c['score']:.2f}")
    Image.fromarray(ov.astype(np.uint8)).save(os.path.splitext(path)[0] + "_sam.jpg", quality=85)
    print(os.path.basename(path), len(kept), "regions:", " ".join(out))
