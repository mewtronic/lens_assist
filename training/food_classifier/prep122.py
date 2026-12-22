"""Build the 122-dish photo set: the 25 Indian dishes (all photos, same train/val/test split as before) plus the
Food-101 dishes (ethz/food101 parquet). Food-101 adds N_TRAIN + N_VAL photos per class from its train split and
N_TEST from its validation split; Indian test photos stay exactly the 1,574 used before, so results compare.
Food-101 photos of dishes that are also Indian classes (burger, pizza, samosa, fried rice) go to train/val only.
usage: prep122.py INDIAN_DATA F101_PARQUET_DIR F101_NAMES_TXT OUT [N_TRAIN=80 N_VAL=10 N_TEST=50]"""
import glob, os, shutil, sys
import pyarrow.parquet as pq

indian, src, names_txt, out = sys.argv[1:5]
n_train, n_val, n_test = (int(x) for x in (sys.argv[5:8] or (80, 10, 50)))
NAMES = open(names_txt).read().split()  # official label order
ALIAS = {"hamburger": "burger"}  # Food-101 name -> Indian class (same dish)
ind = sorted(os.listdir(os.path.join(indian, "train")))
for split in ("train", "val", "test"):
    for c in ind:
        shutil.copytree(os.path.join(indian, split, c), os.path.join(out, split, c), dirs_exist_ok=True)

def rows(split):
    for f in sorted(glob.glob(f"{src}/{split}-*.parquet")):
        for b in pq.ParquetFile(f).iter_batches(batch_size=512, columns=["image", "label"]):
            for img, y in zip(b.column("image").to_pylist(), b.column("label").to_pylist()):
                yield NAMES[y], img["bytes"]

def take(split, quota):  # streams the parquet; the first photos of each class (file order) fill the quota in turn
    count = {}
    for name, data in rows(split):
        c = ALIAS.get(name, name); k = count.get(name, 0); count[name] = k + 1; lo = 0
        for sub, n in quota(c):
            if lo <= k < lo + n:
                os.makedirs(os.path.join(out, sub, c), exist_ok=True)
                open(os.path.join(out, sub, c, f"f101_{name}_{k}.jpg"), "wb").write(data)
                break
            lo += n

take("train", lambda c: [("train", n_train), ("val", n_val)])
take("validation", lambda c: [] if c in ind else [("test", n_test)])
for split in ("train", "val", "test"):
    cs = os.listdir(os.path.join(out, split))
    print(split, len(cs), "classes", sum(len(os.listdir(os.path.join(out, split, c))) for c in cs), "photos")
