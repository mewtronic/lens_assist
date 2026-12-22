"""Fine-tune a mobile image classifier (MobileNetV4-Conv-Medium, ImageNet-pretrained, built for phone NPUs) on
Indian dishes, with augmentation tuned to what Buddy sees: SAM crops of a plate shot by a phone or smart-glasses
camera. usage: train.py DATA_DIR OUT_DIR --aug full|basic [--epochs N]

Augmentation ("full"):
- geometry: random resized crop (30-100% of the image, like a SAM crop of one item), flips, small rotation and
  perspective (camera angle over a plate);
- photometric: TrivialAugmentWide plus colour jitter (restaurant and kitchen lighting, white balance);
- camera: blur (focus), down-then-up scaling and JPEG re-compression (small glasses camera, compressed frames);
- occlusion: random erasing (spoons, hands, other food);
- batch mixing: CutMix / MixUp with label smoothing (regularises the ~5k-image set).
"basic" (the ablation) uses only resized crop and flip.
"""
import argparse, io, json, math, os, random, time
import torch, timm
from torch import nn
from torch.utils.data import DataLoader
from torchvision import datasets
from torchvision.transforms import v2 as T

class Camera:
    """Simulate a small, compressed camera frame: downscale-then-upscale and JPEG artifacts (PIL in, PIL out)."""
    def __call__(self, img):
        from PIL import Image
        if random.random() < 0.25:
            s = random.uniform(0.35, 0.7)
            w, h = img.size
            img = img.resize((max(32, int(w * s)), max(32, int(h * s)))).resize((w, h))
        if random.random() < 0.3:
            b = io.BytesIO(); img.save(b, "JPEG", quality=random.randint(30, 90)); b.seek(0)
            img = Image.open(b).convert("RGB")
        return img



def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("data"); ap.add_argument("out")
    ap.add_argument("--aug", default="full"); ap.add_argument("--epochs", type=int, default=14)
    ap.add_argument("--model", default="mobilenetv4_conv_medium.e500_r256_in1k"); ap.add_argument("--size", type=int, default=224)
    ap.add_argument("--train-size", type=int, default=0, help="train at a lower resolution than test (FixRes); 0 = --size")
    ap.add_argument("--lr", type=float, default=6e-4)
    ap.add_argument("--layer-decay", type=float, default=0, help="layer-wise LR decay for ViTs (e.g. 0.75); 0 = off")
    a = ap.parse_args()
    torch.manual_seed(0); random.seed(0)
    dev = "mps" if torch.backends.mps.is_available() else "cpu"
    MEAN, STD = (0.485, 0.456, 0.406), (0.229, 0.224, 0.225)


    if a.aug == "full":
        train_tf = T.Compose([
            T.RandomResizedCrop(a.train_size or a.size, scale=(0.3, 1.0), ratio=(0.75, 1.33)), T.RandomHorizontalFlip(), T.RandomVerticalFlip(0.1),
            T.RandomApply([T.RandomRotation(20)], p=0.3), T.RandomPerspective(0.2, p=0.2),
            T.TrivialAugmentWide(), T.RandomApply([T.ColorJitter(0.25, 0.25, 0.2, 0.03)], p=0.5),
            T.RandomApply([T.GaussianBlur(5, (0.1, 1.6))], p=0.15), Camera(),
            T.ToImage(), T.ToDtype(torch.float32, scale=True), T.Normalize(MEAN, STD), T.RandomErasing(p=0.25, scale=(0.02, 0.15)),
        ])
    else:
        train_tf = T.Compose([T.RandomResizedCrop(a.size, scale=(0.6, 1.0)), T.RandomHorizontalFlip(),
                              T.ToImage(), T.ToDtype(torch.float32, scale=True), T.Normalize(MEAN, STD)])
    eval_tf = T.Compose([T.Resize(int(a.size * 1.14)), T.CenterCrop(a.size), T.ToImage(), T.ToDtype(torch.float32, scale=True), T.Normalize(MEAN, STD)])

    tr = datasets.ImageFolder(os.path.join(a.data, "train"), train_tf)
    va = datasets.ImageFolder(os.path.join(a.data, "val"), eval_tf)
    te = datasets.ImageFolder(os.path.join(a.data, "test"), eval_tf)
    labels = tr.classes
    assert va.classes == labels and te.classes == labels
    dl = DataLoader(tr, batch_size=48, shuffle=True, num_workers=6, drop_last=True, persistent_workers=True)
    mix = T.RandomChoice([T.CutMix(num_classes=len(labels)), T.MixUp(num_classes=len(labels))]) if a.aug == "full" else None

    model = timm.create_model(a.model, pretrained=True, num_classes=len(labels)).to(dev)
    ema = timm.utils.ModelEmaV3(model, decay=0.998)
    if a.layer_decay:  # ViT fine-tuning: lower learning rates for earlier blocks keep the pretrained features
        from timm.optim import create_optimizer_v2
        opt = create_optimizer_v2(model, opt="adamw", lr=a.lr, weight_decay=0.05, layer_decay=a.layer_decay)
    else:
        opt = torch.optim.AdamW(model.parameters(), lr=a.lr, weight_decay=0.05)
    steps = a.epochs * len(dl); warm = len(dl)
    sched = torch.optim.lr_scheduler.LambdaLR(opt, lambda s: min(1, (s + 1) / warm) * 0.5 * (1 + math.cos(math.pi * min(1, s / steps))))
    loss_fn = nn.CrossEntropyLoss(label_smoothing=0.1)


    @torch.no_grad()
    def evaluate(m, ds):
        m.eval(); top1 = top3 = n = 0; per = {}
        for x, y in DataLoader(ds, batch_size=64, num_workers=4):
            p = m(x.to(dev)).float().cpu()
            t3 = p.topk(3, 1).indices
            top1 += (t3[:, 0] == y).sum().item(); top3 += (t3 == y[:, None]).any(1).sum().item(); n += len(y)
            for yi, pi in zip(y.tolist(), t3[:, 0].tolist()):
                c = per.setdefault(labels[yi], [0, 0]); c[0] += yi == pi; c[1] += 1
        return top1 / n, top3 / n, {k: round(v[0] / v[1], 3) for k, v in per.items()}


    os.makedirs(a.out, exist_ok=True)
    best, log, t0 = 0, [], time.time()
    for ep in range(a.epochs):
        model.train()
        for x, y in dl:
            x, y = x.to(dev), y.to(dev)
            if mix is not None and random.random() < 0.5:
                x, y = mix(x, y)
            loss = loss_fn(model(x), y)
            opt.zero_grad(set_to_none=True); loss.backward(); opt.step(); sched.step(); ema.update(model)
        v1, v3, _ = evaluate(ema.module, va)
        log.append({"epoch": ep + 1, "val_top1": round(v1, 4), "val_top3": round(v3, 4), "loss": round(loss.item(), 3), "min": round((time.time() - t0) / 60, 1)})
        print(log[-1], flush=True)
        if v1 >= best:
            best = v1
            torch.save(ema.module.state_dict(), os.path.join(a.out, "best.pt"))
    model.load_state_dict(torch.load(os.path.join(a.out, "best.pt"), map_location=dev))
    t1, t3, per = evaluate(model, te)
    res = {"model": a.model, "aug": a.aug, "epochs": a.epochs, "size": a.size, "train_size": a.train_size or a.size, "train_images": len(tr), "val_images": len(va),
           "test_images": len(te), "test_top1": round(t1, 4), "test_top3": round(t3, 4), "per_class_top1": per, "log": log, "labels": labels}
    json.dump(res, open(os.path.join(a.out, "result.json"), "w"), indent=1)
    print("TEST top1", round(t1, 4), "top3", round(t3, 4), flush=True)
    os._exit(0)  # persistent DataLoader workers can hang interpreter exit on macOS


if __name__ == "__main__":
    main()
