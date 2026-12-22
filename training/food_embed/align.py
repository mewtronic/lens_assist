"""Make sure every dish we have photos for (25 Indian classifier dishes, 101 Food-101 classes) is in the list exactly
once: an entry that is the same dish becomes that class's entry (keeping its Wikidata id, countries and Hindi name);
other same-dish entries are dropped. Claude Sonnet 5.5 decides "same dish" from the names.
usage: align.py enriched.json food101_names.txt indian_labels(comma) out.json"""
import json, random, sys, time
from anthropic import AnthropicBedrock
client = AnthropicBedrock(aws_region="us-east-1")
dishes = [d for d in json.load(open(sys.argv[1])) if d.get("keep")]
f101 = open(sys.argv[2]).read().split()
indian = sys.argv[3].split(",")
classes = [("indian", c) for c in indian] + [("food101", c) for c in f101]
listing = "\n".join(f"{i}. {d['name']}" for i, d in enumerate(dishes))
SYSTEM = """You match photo-dataset class names to entries of a dish list. For each class, give the indices of list
entries that are the SAME dish (the same thing a person would log; spelling, language or regional names may differ).
Do not match a broader or narrower dish (e.g. 'dumplings' is not 'xiaolongbao' unless the class is generic and the
entry is the generic dish). Reply with a JSON object {"<class>": [indices], ...} only."""
match = {}
for k in range(0, len(classes), 25):
    part = classes[k:k + 25]
    for attempt in range(5):
        try:
            r = client.messages.create(model="us.anthropic.claude-sonnet-5-5", max_tokens=4000, thinking={"type": "between_tools"},
                system=SYSTEM, messages=[{"role": "user", "content": f"DISH LIST:\n{listing}\n\nCLASSES:\n" + "\n".join(c.replace('_', ' ') for _, c in part)}])
            t = "".join(b.text for b in r.content if b.type == "text"); m = json.loads(t[t.find("{"):t.rfind("}") + 1])
            for src, c in part:
                match[(src, c)] = [i for i in m.get(c.replace('_', ' '), m.get(c, [])) if isinstance(i, int) and 0 <= i < len(dishes)]
            break
        except Exception as e:
            time.sleep(3 * (attempt + 1) + random.random())
owner = {}      # dish-list index -> merged entry key
entries = {}    # key -> entry
for (src, c), idx in match.items():
    hit = next((owner[i] for i in idx if i in owner), None)
    if hit is None and c in entries: hit = c
    if hit is not None:  # same dish as a class already placed (burger/hamburger, samosa in both sets)
        e = entries[hit]
        if c not in e["photo_classes"]: e["photo_classes"].append(c)
        e["sources"] = sorted(set(e["sources"]) | {src})
        for i in idx: owner.setdefault(i, hit)
        continue
    base = next((dishes[i] for i in idx), None)
    e = dict(base) if base else {"qid": None, "name": c.replace("_", " ").capitalize(), "hi": None, "countries": [], "continents": [], "wiki_langs": 0, "keep": True}
    e["photo_classes"] = [c]; e["sources"] = [src]
    entries[c] = e
    for i in idx: owner[i] = c
for e in entries.values():  # the Swift app looks up the Indian classifier's label
    e["photo_class"] = next((c for c in e["photo_classes"] if c in indian), e["photo_classes"][0])
used = set(owner)
cls_entry = entries
final = list(cls_entry.values()) + [d for i, d in enumerate(dishes) if i not in used]
json.dump(final, open(sys.argv[4], "w"), ensure_ascii=False, indent=0)
placed = {c for e in entries.values() for c in e["photo_classes"]}
missing = [c for (_, c) in classes if c not in placed]
print(len(final), "dishes;", len(cls_entry), "photo classes;", sum(1 for e in cls_entry.values() if not e.get("qid")), "added new;", "missing:", missing)
