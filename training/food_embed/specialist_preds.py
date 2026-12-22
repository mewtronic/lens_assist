"""A fine-tuned dish classifier (training/food_classifier: the 25-dish run_full, or the 122-dish ConvNeXt-Tiny) on the
same test images, in the same order as embed_images.py, so the two can be combined and scored together. With VAL_DIR
(data122/val) it also scores the validation photos, used only to choose the combination rule.
INDIAN_DATA_DIR may be data122: Food-101 photos in it (f101_*) are skipped, leaving the same 1,574 Indian test photos.
usage: specialist_preds.py RUN_DIR FOOD101_PARQUET_DIR INDIAN_DATA_DIR OUT_DIR [VAL_DIR]"""
import glob, io, json, os, sys
import numpy as np, pyarrow.parquet as pq, torch, timm
from PIL import Image
from torchvision.transforms import v2 as T
run, src, indian, out = sys.argv[1:5]
res = json.load(open(f"{run}/result.json"))
dev = "mps" if torch.backends.mps.is_available() else "cpu"
m = timm.create_model(res["model"], pretrained=False, num_classes=len(res["labels"]))
m.load_state_dict(torch.load(f"{run}/best.pt", map_location="cpu")); m = m.eval().to(dev)
S = res["size"]
tf = T.Compose([T.Resize(int(S * 1.14)), T.CenterCrop(S), T.ToImage(), T.ToDtype(torch.float32, scale=True),
                T.Normalize((0.485, 0.456, 0.406), (0.229, 0.224, 0.225))])
def run_all(name, loaders):
    probs, batch = [], []
    def flush():
        with torch.no_grad(): probs.append(torch.softmax(m(torch.stack(batch).to(dev)), 1).cpu().numpy().astype(np.float16))
        batch.clear()
    for load in loaders:
        batch.append(tf(load().convert("RGB")))
        if len(batch) == 128: flush()
    if batch: flush()
    P = np.concatenate(probs); np.save(f"{out}/{name}_specialist.npy", P); print(name, P.shape, flush=True)
run_all("indian_test", ((lambda p=p: Image.open(p)) for p in sorted(glob.glob(f"{indian}/test/*/*.jpg")) if not os.path.basename(p).startswith("f101_")))
if len(sys.argv) > 5:
    run_all("val122", ((lambda p=p: Image.open(p)) for p in sorted(glob.glob(f"{sys.argv[5]}/*/*.jpg"))))
def f101():
    for f in sorted(glob.glob(f"{src}/validation-*.parquet")):
        for b in pq.ParquetFile(f).iter_batches(batch_size=256, columns=["image"]):
            for img in b.column("image").to_pylist(): yield (lambda d=img["bytes"]: Image.open(io.BytesIO(d)))
run_all("food101_test", f101())
json.dump(res["labels"], open(f"{out}/specialist_labels.json", "w"))
