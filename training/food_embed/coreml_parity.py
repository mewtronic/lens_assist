"""Check that Apple's Core ML MobileCLIP-S2 image encoder (the one the app runs) gives the same embeddings as the
OpenCLIP MobileCLIP-S2 used for dish names and prototypes. usage: coreml_parity.py image_s2.mlpackage img1.jpg ..."""
import sys, numpy as np, torch, open_clip, coremltools as ct
from PIL import Image
m = ct.models.MLModel(sys.argv[1], compute_units=ct.ComputeUnit.CPU_ONLY)
spec = m.get_spec()
for i in spec.description.input: print("input", i.name, i.type.WhichOneof("Type"), i.type.imageType.width if i.type.HasField("imageType") else i.type.multiArrayType.shape)
for o in spec.description.output: print("output", o.name, list(o.type.multiArrayType.shape))
model, _, pre = open_clip.create_model_and_transforms("hf-hub:apple/MobileCLIP-S2-OpenCLIP"); model.eval()
inp = spec.description.input[0]; W = inp.type.imageType.width or 256
cos = []
for p in sys.argv[2:]:
    im = Image.open(p).convert("RGB")
    with torch.no_grad(): a = torch.nn.functional.normalize(model.encode_image(pre(im)[None]).float(), dim=-1)[0].numpy()
    # open_clip preprocessing: resize shorter side to W, centre crop W x W, then the model's own normalisation.
    w, h = im.size; k = W / min(w, h); r = im.resize((round(w * k), round(h * k)), Image.BICUBIC)
    l, t = (r.width - W) // 2, (r.height - W) // 2; r = r.crop((l, t, l + W, t + W))
    out = m.predict({inp.name: r}); b = np.array(next(iter(out.values()))).reshape(-1); b = b / np.linalg.norm(b)
    cos.append(float(a @ b))
print("cosine(Core ML, OpenCLIP):", [round(c, 4) for c in cos])
print("open_clip normalisation:", pre.transforms[-1])
