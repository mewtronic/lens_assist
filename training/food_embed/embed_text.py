"""Text embedding per dish with MobileCLIP-S2: the average of three prompts (name; name + what it looks like;
name + where it is from). usage: embed_text.py dishes.json OUT_DIR"""
import json, sys, numpy as np, torch, open_clip
dishes = json.load(open(sys.argv[1])); out = sys.argv[2]
model, _, _ = open_clip.create_model_and_transforms("hf-hub:apple/MobileCLIP-S2-OpenCLIP")
tok = open_clip.get_tokenizer("hf-hub:apple/MobileCLIP-S2-OpenCLIP")
model = model.eval()
def prompts(d):
    n = d["name"]; c = (d.get("countries") or [None])[0]
    p = [f"a photo of {n}, a type of food.", f"a photo of {n}: {d.get('desc') or 'a dish'}"]
    p.append(f"a photo of {n}, a dish from {c}." if c else f"a close-up photo of {n} on a plate.")
    return p
embs = []
with torch.no_grad():
    for i in range(0, len(dishes), 256):
        part = dishes[i:i + 256]; ps = [p for d in part for p in prompts(d)]
        e = torch.nn.functional.normalize(model.encode_text(tok(ps)).float(), dim=-1).view(len(part), 3, -1).mean(1)
        embs.append(torch.nn.functional.normalize(e, dim=-1).numpy())
E = np.concatenate(embs).astype(np.float32)
np.save(f"{out}/text_emb.npy", E); print(E.shape)
