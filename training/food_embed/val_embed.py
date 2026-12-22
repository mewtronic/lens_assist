"""MobileCLIP-S2 embeddings of the 122-dish validation photos (../food_classifier/prep122.py, data122/val), used only to
choose the rule that combines the dish matcher with the fine-tuned classifier. Writes val122_emb.npy,
val122_labels.txt (class folder) and val122_groups.txt (indian / food101). usage: val_embed.py VAL_DIR OUT_DIR"""
import glob, os, sys
import numpy as np, torch, open_clip
from PIL import Image
val, out = sys.argv[1:3]
dev = "mps" if torch.backends.mps.is_available() else "cpu"
model, _, pre = open_clip.create_model_and_transforms("hf-hub:apple/MobileCLIP-S2-OpenCLIP")
model = model.eval().to(dev)
paths = sorted(glob.glob(f"{val}/*/*.jpg")); embs = []
for i in range(0, len(paths), 64):
    x = torch.stack([pre(Image.open(p).convert("RGB")) for p in paths[i:i + 64]]).to(dev)
    with torch.no_grad(): embs.append(torch.nn.functional.normalize(model.encode_image(x).float(), dim=-1).cpu().numpy().astype(np.float16))
np.save(f"{out}/val122_emb.npy", np.concatenate(embs))
open(f"{out}/val122_labels.txt", "w").write("\n".join(p.split("/")[-2] for p in paths))
open(f"{out}/val122_groups.txt", "w").write("\n".join("food101" if os.path.basename(p).startswith("f101_") else "indian" for p in paths))
print("val122", len(paths), "photos")
