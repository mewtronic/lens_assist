"""Image embeddings with MobileCLIP-S2 (OpenCLIP port of the model Apple ships for Core ML).
Food-101 (HF ethz/food101 parquet): up to N_PROTO train images per class (for prototypes) and the full validation
split (the official test set). Indian dishes: the train/test folders made by ../food_classifier/prepare.py.
usage: embed_images.py FOOD101_PARQUET_DIR INDIAN_DATA_DIR OUT_DIR [N_PROTO]"""
import glob, io, os, sys
import numpy as np, pyarrow.parquet as pq, torch, open_clip
from PIL import Image

src, indian, out = sys.argv[1], sys.argv[2], sys.argv[3]
n_proto = int(sys.argv[4]) if len(sys.argv) > 4 else 100
os.makedirs(out, exist_ok=True)
dev = "mps" if torch.backends.mps.is_available() else "cpu"
model, _, pre = open_clip.create_model_and_transforms("hf-hub:apple/MobileCLIP-S2-OpenCLIP")
model = model.eval().to(dev)

def embed(images):
    x = torch.stack([pre(im.convert("RGB")) for im in images]).to(dev)
    with torch.no_grad():
        e = model.encode_image(x).float()
    return torch.nn.functional.normalize(e, dim=-1).cpu().numpy().astype(np.float16)

def run(name, items):  # items: iterable of (PIL loader, label)
    embs, labels, batch, lab = [], [], [], []
    for load, y in items:
        batch.append(load()); lab.append(y)
        if len(batch) == 128:
            embs.append(embed(batch)); labels += lab; batch, lab = [], []
            if len(labels) % 2560 == 0: print(name, len(labels), flush=True)
    if batch: embs.append(embed(batch)); labels += lab
    np.save(f"{out}/{name}_emb.npy", np.concatenate(embs)); open(f"{out}/{name}_labels.txt", "w").write("\n".join(labels))
    print(name, "done", len(labels), flush=True)

f101_names = None
def f101(split, cap):
    global f101_names
    seen = {}
    for f in sorted(glob.glob(f"{src}/{split}-*.parquet")):
        t = pq.ParquetFile(f)
        if f101_names is None:
            meta = t.schema_arrow.field("label").type
            f101_names = list(getattr(meta, "dictionary", None) or [])
        for b in t.iter_batches(batch_size=256, columns=["image", "label"]):
            for img, y in zip(b.column("image").to_pylist(), b.column("label").to_pylist()):
                if cap and seen.get(y, 0) >= cap: continue
                seen[y] = seen.get(y, 0) + 1
                yield (lambda d=img["bytes"]: Image.open(io.BytesIO(d))), str(y)

def folder(split):
    for p in sorted(glob.glob(f"{indian}/{split}/*/*.jpg")):
        yield (lambda p=p: Image.open(p)), p.split("/")[-2]

run("indian_train", folder("train"))
run("indian_test", folder("test"))
run("food101_train", f101("train", n_proto))
run("food101_test", f101("validation", 0))
