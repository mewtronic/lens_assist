"""Augmentation ablation on photos like Buddy's: score two trained classifiers on the held-out test set, clean and
under camera-style degradations (same degraded images for both models, fixed seed).
usage: robustness.py DATA_DIR out.json RUN [RUN ...]   (each RUN dir holds best.pt and result.json)"""
import io, json, os, random, sys
import torch, timm
from PIL import Image, ImageEnhance, ImageFilter
from torchvision import datasets
from torchvision.transforms import v2 as T

MEAN, STD = (0.485, 0.456, 0.406), (0.229, 0.224, 0.225)

def jpeg(im, q):
    b = io.BytesIO(); im.save(b, "JPEG", quality=q); b.seek(0); return Image.open(b).convert("RGB")

def tight_crop(im, rnd):  # a SAM region crop: 45-70% of the photo, off-centre
    w, h = im.size; s = rnd.uniform(0.45, 0.7); cw, ch = int(w * s), int(h * s)
    x, y = rnd.randint(0, w - cw), rnd.randint(0, h - ch); return im.crop((x, y, x + cw, y + ch))

def low_res(im, rnd):  # small glasses/phone crop: 64 px then upscaled
    w, h = im.size; k = 64 / max(w, h); return im.resize((max(1, int(w * k)), max(1, int(h * k))), Image.BILINEAR).resize((w, h), Image.BILINEAR)

def dim_warm(im, rnd):  # dim restaurant light with a warm cast
    im = ImageEnhance.Brightness(im).enhance(0.55)
    r, g, b = im.split(); r = r.point(lambda v: min(255, int(v * 1.15))); b = b.point(lambda v: int(v * 0.8))
    return Image.merge("RGB", (r, g, b))

DEGRADE = {
    "clean": lambda im, rnd: im,
    "tight_crop": tight_crop,
    "low_res_64px": low_res,
    "jpeg_q15": lambda im, rnd: jpeg(im, 15),
    "blur_r2": lambda im, rnd: im.filter(ImageFilter.GaussianBlur(2)),
    "dim_warm_light": dim_warm,
    "tilt_25deg": lambda im, rnd: im.rotate(rnd.choice([-25, 25]), resample=Image.BILINEAR, expand=False, fillcolor=(235, 235, 235)),
    "all_combined": lambda im, rnd: jpeg(low_res(dim_warm(tight_crop(im, rnd), rnd), rnd).filter(ImageFilter.GaussianBlur(1)), 30),
}

def main():
    data, out, runs = sys.argv[1], sys.argv[2], sys.argv[3:]
    dev = "mps" if torch.backends.mps.is_available() else "cpu"
    te = datasets.ImageFolder(os.path.join(data, "test"))
    tf = T.Compose([T.Resize(int(224 * 1.14)), T.CenterCrop(224), T.ToImage(), T.ToDtype(torch.float32, scale=True), T.Normalize(MEAN, STD)])
    models = {}
    for r in runs:
        res = json.load(open(os.path.join(r, "result.json")))
        m = timm.create_model(res["model"], pretrained=False, num_classes=len(res["labels"]))  # same input size/norm for all
        m.load_state_dict(torch.load(os.path.join(r, "best.pt"), map_location="cpu")); models[os.path.basename(r.rstrip("/"))] = m.eval().to(dev)
        assert res["labels"] == te.classes
    report = {"test_images": len(te), "models": list(models), "top1": {}}
    for name, fn in DEGRADE.items():
        rnd = random.Random(7); correct = {k: 0 for k in models}
        batch, ys = [], []
        def flush():
            x = torch.stack(batch).to(dev)
            with torch.no_grad():
                for k, m in models.items(): correct[k] += (m(x).argmax(1).cpu() == torch.tensor(ys)).sum().item()
            batch.clear(); ys.clear()
        for path, y in te.samples:
            batch.append(tf(fn(Image.open(path).convert("RGB"), rnd))); ys.append(y)
            if len(batch) == 64: flush()
        if batch: flush()
        report["top1"][name] = {k: round(v / len(te), 4) for k, v in correct.items()}
        print(name, report["top1"][name], flush=True)
    json.dump(report, open(out, "w"), indent=1)

if __name__ == "__main__":
    main()
