"""Build Buddy's dish list from Wikidata (CC0): dishes and foods with >= 3 Wikipedia language editions, grouped by
country of origin, ranked by the number of language editions (a popularity proxy), taking the top countries of
each continent. Our 25 Indian classifier dishes and Food-101's 101 classes are always included (they have photos).
usage: build_dishes.py ROWS_DIR COUNTRIES_JSON OUT_JSON [TARGET]"""
import collections, glob, json, re, sys

rows_dir, countries_path, out_path = sys.argv[1:4]
target = int(sys.argv[4]) if len(sys.argv) > 4 else 3000
qid = lambda u: u.rsplit("/", 1)[-1]
items = {}
for f in glob.glob(f"{rows_dir}/rows_*.json"):
    kind = f.split("rows_")[1][:-5]
    for r in json.load(open(f)):
        q = qid(r["item"]["value"])
        it = items.setdefault(q, {"qid": q, "en": r["en"]["value"], "hi": None, "countries": set(), "links": 0, "kinds": set()})
        it["links"] = max(it["links"], int(r["links"]["value"])); it["kinds"].add(kind)
        if "hi" in r: it["hi"] = r["hi"]["value"]
        if "country" in r: it["countries"].add(qid(r["country"]["value"]))
countries = json.load(open(countries_path))  # qid -> {"name", "continent"}
# Wikidata's continent (P30) is odd for some historical or transcontinental entries; fix the ones that matter.
FIX = {"Ottoman Empire": "Europe", "Middle East": "Asia", "Russian Empire": "Europe", "Levant": "Asia", "Turkey": "Asia",
       "Egypt": "Africa", "Russia": "Europe", "Georgia": "Asia", "Armenia": "Asia"}
for c in countries.values():
    if c["name"] in FIX: c["continent"] = FIX[c["name"]]
# Always include these (South Asia first: Buddy's users), even if Wikipedia covers their food less.
MUST = {"India", "Pakistan", "Bangladesh", "Sri Lanka", "Nepal", "Ethiopia", "Kenya", "Lebanon", "Israel", "Saudi Arabia",
        "Singapore", "Cuba", "Puerto Rico", "Hungary", "Portugal", "Netherlands", "Senegal", "Tanzania"}
print(len(items), "candidate items")

# Drop obvious non-dishes by name (generic categories and cuisines); the language model pass removes the rest.
bad = re.compile(r"\b(cuisine|food|foods|dish|dishes|ingredient|meal|list of|recipe|brand)\b", re.I)
cands = [it for it in items.values() if not bad.search(it["en"]) and not re.match(r"^Q\d+$", it["en"])]

# Continent quotas for countries: the top countries of each continent by how much of their food is on Wikipedia.
by_country = collections.defaultdict(list)
for it in cands:
    for c in it["countries"]:
        if c in countries: by_country[c].append(it)
weight = {c: sum(min(it["links"], 60) for it in v) for c, v in by_country.items()}
TOP = {"Asia": 14, "Europe": 14, "Africa": 9, "North America": 8, "South America": 7, "Oceania": 3}
chosen = []
for cont, k in TOP.items():
    cs = sorted((c for c in by_country if countries[c].get("continent") == cont), key=lambda c: -weight[c])[:k]
    cs += [c for c in by_country if countries[c].get("continent") == cont and countries[c]["name"] in MUST and c not in cs]
    chosen += cs
    print(cont, [countries[c]["name"] for c in cs])
picked = {}
# Round-robin over chosen countries by popularity rank, so every country contributes its most common dishes.
queues = {c: sorted(by_country[c], key=lambda it: -it["links"]) for c in chosen}
share = {c: max(20, int(target * 0.8 * weight[c] / sum(weight[x] for x in chosen))) for c in chosen}
for c in chosen:  # South Asia: every dish Wikipedia knows well enough
    if countries[c]["name"] in {"India", "Pakistan", "Bangladesh", "Sri Lanka", "Nepal"}: share[c] = max(share[c], 400 if countries[c]["name"] == "India" else 60)
for c in chosen:
    for it in queues[c][:share[c]]:
        picked[it["qid"]] = it
# Fill with the most widespread dishes of no single country (omelette, salad, soup types...).
glob_items = sorted((it for it in cands if not (it["countries"] & set(chosen)) and it["qid"] not in picked), key=lambda it: -it["links"])
for it in glob_items:
    if len(picked) >= target: break
    if it["links"] >= 8: picked[it["qid"]] = it
out = []
for it in sorted(picked.values(), key=lambda it: -it["links"]):
    cs = [countries[c]["name"] for c in it["countries"] if c in countries]
    conts = sorted({countries[c].get("continent") for c in it["countries"] if c in countries and countries[c].get("continent")})
    out.append({"qid": it["qid"], "name": it["en"], "hi": it["hi"], "countries": cs, "continents": conts, "wiki_langs": it["links"]})
json.dump(out, open(out_path, "w"), ensure_ascii=False, indent=0)
print(len(out), "dishes ->", out_path, "| with Hindi label:", sum(1 for d in out if d["hi"]))
cc = collections.Counter(c for d in out for c in d["countries"]); print("by country:", cc.most_common(30))
print("by continent:", collections.Counter(c for d in out for c in d["continents"]).most_common())
