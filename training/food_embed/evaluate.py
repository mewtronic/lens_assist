"""Accuracy of dish recognition by embedding, in the full dish-list label space.
Zero-shot: image vs dish-name text embeddings. Prototypes: add the mean image embedding of training photos for dishes
we have photos of. To see whether prototypes pull predictions away from dishes without photos, only the Indian
dishes and every second Food-101 class get prototypes; the other Food-101 classes stay text-only.
The prototype weight is chosen on held-out training photos (not the test set).
usage: evaluate.py dishes.json EMB_DIR food101_names.txt out.json"""
import json, sys, numpy as np
dishes = json.load(open(sys.argv[1])); D = sys.argv[2]; f101 = open(sys.argv[3]).read().split()
T = np.load(f"{D}/text_emb.npy")
idx = {c: i for i, d in enumerate(dishes) for c in d.get("photo_classes", [])}
def load(n, f101_ids=False):
    X = np.load(f"{D}/{n}_emb.npy").astype(np.float32); L = open(f"{D}/{n}_labels.txt").read().split("\n")
    if f101_ids: L = [f101[int(l)] for l in L]
    return X, np.array([idx[l] for l in L]), L
Xi_tr, yi_tr, _ = load("indian_train"); Xi_te, yi_te, _ = load("indian_test")
Xf_tr, yf_tr, Lf_tr = load("food101_train", True); Xf_te, yf_te, Lf_te = load("food101_test", True)
proto_classes = set(l for l in idx if l not in f101 or f101.index(l) % 2 == 0)  # Indian + even Food-101 classes
rng = np.random.default_rng(7)
def split(X, y):  # 80% for prototypes, 20% to choose the weight
    m = rng.random(len(y)) < 0.8; return (X[m], y[m]), (X[~m], y[~m])
(pi, ti), (pf, tf) = split(Xi_tr, yi_tr), split(Xf_tr, yf_tr)
def protos(Xs, ys):
    P = np.zeros_like(T); has = np.zeros(len(T), bool)
    for X, y in zip(Xs, ys):
        for c in np.unique(y):
            if any(n in proto_classes for n in dishes[c]["photo_classes"]): P[c] += X[y == c].sum(0); has[c] = True
    P[has] /= np.linalg.norm(P[has], axis=1, keepdims=True); return P, has
def scores(X, P, has, a, b=0.0):
    # Photo prototypes give image-image similarities (~0.5-0.9), far above image-text ones (~0.2-0.35), so they are
    # added with an offset b: s = x.T + a (x.P - b), only for dishes that have a prototype.
    s = X @ T.T
    if a: s = s + a * np.where(has, X @ P.T - b, 0)
    return s
def acc(s, y, k=1):
    top = np.argsort(-s, axis=1)[:, :k]; return float(np.mean([y[i] in top[i] for i in range(len(y))]))
def report(P, has, a, b=0.0):
    r = {}
    for name, X, y in (("indian", Xi_te, yi_te), ("food101", Xf_te, yf_te)):
        s = scores(X, P, has, a, b); r[name] = {"top1": round(acc(s, y), 4), "top5": round(acc(s, y, 5), 4), "n": len(y)}
    s = scores(Xf_te, P, has, a, b); pc = np.array([has[c] for c in yf_te])
    r["food101_with_prototype"] = round(acc(s[pc], yf_te[pc]), 4); r["food101_text_only"] = round(acc(s[~pc], yf_te[~pc]), 4)
    return r
# Choose the prototype weight on held-out training photos (min over the three groups, so no group is sacrificed).
P, has = protos([pi[0], pf[0]], [pi[1], pf[1]])
cands = []
pcm = np.array([has[c] for c in tf[1]])
for a in (0, 0.25, 0.5, 1.0, 1.5):
    for b in ((0.0,) if a == 0 else (0.5, 0.6, 0.65, 0.7, 0.75, 0.8, 0.85, 0.9, 1.0)):
        si, sf = scores(ti[0], P, has, a, b), scores(tf[0], P, has, a, b)
        g = [acc(si, ti[1]), acc(sf[pcm], tf[1][pcm]), acc(sf[~pcm], tf[1][~pcm])]
        cands.append((round(min(g), 4), round(float(np.mean(g)), 4), -a, b, [round(x, 3) for x in g]))
cands.sort(reverse=True)
for c in cands[:5]: print("weight", -c[2], "offset", c[3], "groups (indian, food101 proto, food101 text-only)", c[4])
_, _, na, b, _ = cands[0]; a = -na  # best worst-group accuracy on held-out photos
# Temperature: the logit scale whose softmax probabilities best fit the held-out photos (lowest log loss).
def nll(sc, y, k):
    z = k * sc; z = z - z.max(1, keepdims=True); return float(np.mean(np.log(np.exp(z).sum(1)) - z[np.arange(len(y)), y]))
hs = np.concatenate([scores(ti[0], P, has, a, b), scores(tf[0], P, has, a, b)]); hy = np.concatenate([ti[1], tf[1]])
logit_scale = min((nll(hs, hy, k), k) for k in (10, 20, 30, 40, 50, 60, 80, 100, 130, 160, 200))[1]
print("logit scale", logit_scale)
Pall, hall = protos([Xi_tr, Xf_tr], [yi_tr, yf_tr])
out = {"dishes": len(T), "label_space": "all dishes in the list (top-1 counts only the exact entry)",
       "food101_101way_zero_shot_top1": round(acc((Xf_te @ T[[idx[c] for c in f101]].T), np.array([f101.index(l) for l in Lf_te])), 4),
       "zero_shot": report(P, has, 0), "prototype_weight": a, "prototype_offset": b, "logit_scale": logit_scale,
       "held_out_choice": cands[0][4], "with_prototypes": report(Pall, hall, a, b)}
print(json.dumps(out, indent=1)); json.dump(out, open(sys.argv[4], "w"), indent=1)
np.save(f"{D}/proto_emb.npy", Pall.astype(np.float32)); np.save(f"{D}/proto_has.npy", hall)

# Fused with the fine-tuned dish classifier: use its dish when it is >= MIN_PROB sure and the matcher ranks that dish
# in its top WITHIN (WITHIN = all dishes: trust the classifier whenever it is sure). With validation photos
# (val_embed.py + specialist_preds.py VAL_DIR) the rule is chosen there; otherwise it is fixed in advance at 0.6 / 5.
import os
if os.path.exists(f"{D}/indian_test_specialist.npy"):
    spec_labels = json.load(open(f"{D}/specialist_labels.json"))
    def fused(X, y, S, min_prob, within):
        s = scores(X, Pall, hall, a, b); top = np.argsort(-s, axis=1)[:, :within]; pred = top[:, 0].copy()
        sl, sp = S.argmax(1), S.max(1)
        for i in range(len(y)):
            e = idx.get(spec_labels[sl[i]])
            if sp[i] >= min_prob and e is not None and e in top[i]: pred[i] = e
        return round(float(np.mean(pred == y)), 4)
    Si = np.load(f"{D}/indian_test_specialist.npy").astype(np.float32); Sf = np.load(f"{D}/food101_test_specialist.npy").astype(np.float32)
    alone = lambda S, y: round(float(np.mean(np.array([idx[spec_labels[k]] for k in S.argmax(1)]) == y)), 4)
    out["specialist"] = {"classes": len(spec_labels), "alone_indian_top1": alone(Si, yi_te), "alone_food101_top1": alone(Sf, yf_te)}
    grid = [(p, w) for p in (0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9) for w in (1, 3, 5, 10, 50, len(dishes))]
    rule, how = (0.6, 5), "fixed in advance"
    if os.path.exists(f"{D}/val122_specialist.npy"):
        Xv = np.load(f"{D}/val122_emb.npy").astype(np.float32); Sv = np.load(f"{D}/val122_specialist.npy").astype(np.float32)
        yv = np.array([idx[l] for l in open(f"{D}/val122_labels.txt").read().split("\n")])
        gv = np.array(open(f"{D}/val122_groups.txt").read().split("\n"))
        val = {r: [fused(Xv[gv == g], yv[gv == g], Sv[gv == g], *r) for g in ("indian", "food101")] for r in grid}
        rule = max(grid, key=lambda r: (round(float(np.mean(val[r])), 4), r[0], -r[1]))  # ties: stricter rule
        how = f"chosen on {len(yv)} validation photos (mean of Indian and Food-101 accuracy: {val[rule]})"
    out["fused"] = {"rule": f"classifier's dish if its probability >= {rule[0]} and the matcher ranks it in the top {rule[1]}",
                    "min_prob": rule[0], "within_top": rule[1], "how_chosen": how,
                    "indian": fused(Xi_te, yi_te, Si, *rule), "food101": fused(Xf_te, yf_te, Sf, *rule),
                    "test_sensitivity_not_used_for_choice": {f"{p}/{w}": [fused(Xi_te, yi_te, Si, p, w), fused(Xf_te, yf_te, Sf, p, w)]
                                    for p in (0.5, 0.6, 0.8) for w in (5, 50, len(dishes))}}
    print(json.dumps({k: out[k] for k in ("specialist", "fused")}, indent=1)); json.dump(out, open(sys.argv[4], "w"), indent=1)
