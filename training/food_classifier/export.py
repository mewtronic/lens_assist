"""Convert the trained classifier to Core ML (FP16, runs on the iPhone's Neural Engine) and check that the
Core ML model agrees with PyTorch on the test set. usage: export.py RUN_DIR DATA_DIR OUT.mlpackage"""
import json, os, sys
import coremltools as ct, numpy as np, timm, torch
from PIL import Image

run, data, dst = sys.argv[1:4]
res = json.load(open(os.path.join(run, "result.json")))
labels, size = res["labels"], res["size"]
net = timm.create_model(res["model"], pretrained=False, num_classes=len(labels))
net.load_state_dict(torch.load(os.path.join(run, "best.pt"), map_location="cpu"))
net.eval()


class WithNorm(torch.nn.Module):
    """Image in (0-1 RGB after Core ML's 1/255 scale) -> softmax probabilities; normalisation baked in."""
    def __init__(self, m):
        super().__init__(); self.m = m
        self.register_buffer("mean", torch.tensor([0.485, 0.456, 0.406]).view(1, 3, 1, 1))
        self.register_buffer("std", torch.tensor([0.229, 0.224, 0.225]).view(1, 3, 1, 1))
    def forward(self, x):
        return torch.softmax(self.m((x - self.mean) / self.std), dim=1)


wrapped = WithNorm(net).eval()
traced = torch.jit.trace(wrapped, torch.rand(1, 3, size, size))
mlm = ct.convert(traced, inputs=[ct.ImageType(name="image", shape=(1, 3, size, size), scale=1 / 255.0, color_layout=ct.colorlayout.RGB)],
                 classifier_config=ct.ClassifierConfig(labels), compute_precision=ct.precision.FLOAT16,
                 minimum_deployment_target=ct.target.iOS17, convert_to="mlprogram")
mlm.short_description = f"Dish classifier for Buddy's food log ({res['model']}, {len(labels)} dishes, fine-tuned with augmentation)."
mlm.save(dst)

# Parity check on the test set: centre crop like the app's crop resize.
ok = agree = n = 0
for lab in labels:
    d = os.path.join(data, "test", lab)
    for f in sorted(os.listdir(d))[:25]:
        img = Image.open(os.path.join(d, f)).convert("RGB")
        w, h = img.size; s = min(w, h)
        img = img.crop(((w - s) // 2, (h - s) // 2, (w + s) // 2, (h + s) // 2)).resize((size, size))
        out = mlm.predict({"image": img})
        x = torch.from_numpy(np.asarray(img, dtype=np.float32) / 255).permute(2, 0, 1)[None]
        tp = labels[int(wrapped(x).argmax())]
        ok += out["classLabel"] == lab; agree += out["classLabel"] == tp; n += 1
print(json.dumps({"coreml_top1_on_sample": round(ok / n, 3), "coreml_agrees_with_pytorch": round(agree / n, 3), "n": n}))
