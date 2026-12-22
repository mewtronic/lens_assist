"""Write the app's dish table and vectors: ios/Buddy/dishes.json and ios/Buddy/dish_vectors.bin (Float16, one row per
dish: text embedding + weight x photo prototype, where training photos exist for that dish - here all of them).
usage: make_app_files.py dishes_final.json EMB_DIR eval.json OUT_DIR"""
import json, sys, numpy as np
dishes, D, ev, out = json.load(open(sys.argv[1])), sys.argv[2], json.load(open(sys.argv[3])), sys.argv[4]
f101 = open("food101_names.txt").read().split()
T = np.load(f"{D}/text_emb.npy").astype(np.float32)
idx = {c: i for i, d in enumerate(dishes) for c in d.get("photo_classes", [])}
P = np.zeros_like(T)
for n, ids in (("indian_train", False), ("food101_train", True)):
    X = np.load(f"{D}/{n}_emb.npy").astype(np.float32); L = open(f"{D}/{n}_labels.txt").read().split("\n")
    for x, l in zip(X, L): P[idx[f101[int(l)] if ids else l]] += x
has = np.linalg.norm(P, axis=1) > 0; P[has] /= np.linalg.norm(P[has], axis=1, keepdims=True)
W = T + ev["prototype_weight"] * P
W.astype(np.float16).tofile(f"{out}/dish_vectors.bin")
keep = ("name", "hi", "countries", "serving_g", "kcal", "protein_g", "carb_g", "fat_g", "fibre_g", "g_per_cm2", "piece_g", "ingredients", "photo_class")
rows = [{k: d.get(k) for k in keep if d.get(k) is not None} for d in dishes]
for i, r in enumerate(rows):  # score offset for dishes with a photo prototype: s = x.W + bias
    if has[i] and ev["prototype_weight"]: r["bias"] = round(-ev["prototype_weight"] * ev["prototype_offset"], 5)
json.dump({"dim": int(T.shape[1]), "logit_scale": ev["logit_scale"], "specialist": {"min_prob": ev.get("fused", {}).get("min_prob", 0.6), "within_top": ev.get("fused", {}).get("within_top", 5)},
           "source": "Wikidata (CC0) dish list; nutrition, servings and ingredients are typical-recipe estimates (Claude Sonnet 5.5) except where the app finds an INDB row",
           "dishes": rows}, open(f"{out}/dishes.json", "w"), ensure_ascii=False, separators=(",", ":"))
print(len(rows), "dishes;", int(has.sum()), "with photo prototypes; vectors", W.shape, "->", out)
