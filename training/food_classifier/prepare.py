"""Download two Indian-food image sets from Hugging Face, merge their labels into one list of dishes, and write
train/val/test folders. Images that appear in more than one split (the sets overlap: both were collected from
the web) are removed from val/test by perceptual hash, so test accuracy isn't inflated.

Sources (images are not redistributed; they stay on the training machine):
- rajistics/indian_food_images (20 classes)
- bharat-raghunathan/indian-foods-dataset (15 classes, CC0)
usage: prepare.py OUT_DIR
"""
import io, json, os, random, sys, urllib.request
import pyarrow.parquet as pq
from PIL import Image

OUT = sys.argv[1]
SOURCES = {
    "rajistics/indian_food_images": {
        "burger": "burger", "butter_naan": "naan", "chai": "chai", "chapati": "chapati", "chole_bhature": "chole_bhature",
        "dal_makhani": "dal_makhani", "dhokla": "dhokla", "fried_rice": "fried_rice", "idli": "idli", "jalebi": "jalebi",
        "kaathi_rolls": "kathi_roll", "kadai_paneer": "paneer_curry", "kulfi": "kulfi", "masala_dosa": "dosa", "momos": "momos",
        "paani_puri": "pani_puri", "pakode": "pakora", "pav_bhaji": "pav_bhaji", "pizza": "pizza", "samosa": "samosa"},
    "bharat-raghunathan/indian-foods-dataset": {
        "biryani": "biryani", "cholebhature": "chole_bhature", "dabeli": "dabeli", "dal": "dal", "dhokla": "dhokla",
        "dosa": "dosa", "jalebi": "jalebi", "kathiroll": "kathi_roll", "kofta": "kofta", "naan": "naan", "pakora": "pakora",
        "paneer": "paneer_curry", "panipuri": "pani_puri", "pavbhaji": "pav_bhaji", "vadapav": "vada_pav"},
}


def get(url):
    with urllib.request.urlopen(url, timeout=600) as r:
        return r.read()


def dhash(img, n=8):
    g = img.convert("L").resize((n + 1, n))
    p = list(g.getdata())
    return sum(1 << i for i in range(n * n) if p[(i // n) * (n + 1) + i % n] > p[(i // n) * (n + 1) + i % n + 1])


random.seed(0)
items = []  # (split, unified_label, PIL image, hash)
for repo, mapping in SOURCES.items():
    info = json.loads(get(f"https://datasets-server.huggingface.co/info?dataset={repo}"))
    feats = next(iter(info["dataset_info"].values()))["features"]
    names = next(v["names"] for v in feats.values() if v.get("_type") == "ClassLabel")
    label_col = next(k for k, v in feats.items() if v.get("_type") == "ClassLabel")
    for split in ("train", "test"):
        urls = json.loads(get(f"https://huggingface.co/api/datasets/{repo}/parquet/default/{split}"))
        for u in urls:
            for row in pq.read_table(io.BytesIO(get(u))).to_pylist():
                try:
                    img = Image.open(io.BytesIO(row["image"]["bytes"])).convert("RGB")
                except Exception:
                    continue
                img.thumbnail((320, 320))
                items.append([split, mapping[names[row[label_col]]], img, dhash(img)])
        print(repo, split, "done", len(items), flush=True)

# Validation: 10% of train, per class.
for it in items:
    if it[0] == "train" and random.random() < 0.1:
        it[0] = "val"
train_hashes = {it[3] for it in items if it[0] == "train"}
seen, dropped, kept = set(), 0, []
for it in items:
    if it[0] != "train" and (it[3] in train_hashes or it[3] in seen):
        dropped += 1          # duplicate of a training image (or of another eval image)
        continue
    if it[0] != "train":
        seen.add(it[3])
    kept.append(it)
counts = {}
for i, (split, label, img, _) in enumerate(kept):
    d = os.path.join(OUT, split, label)
    os.makedirs(d, exist_ok=True)
    img.save(os.path.join(d, f"{i}.jpg"), quality=92)
    counts.setdefault(label, {}).setdefault(split, 0)
    counts[label][split] += 1
labels = sorted(counts)
json.dump({"labels": labels, "counts": counts, "dropped_duplicates": dropped}, open(os.path.join(OUT, "summary.json"), "w"), indent=1)
print(len(labels), "classes;", sum(sum(c.values()) for c in counts.values()), "images; duplicates dropped from val/test:", dropped)
