"""For each Wikidata dish: keep or drop (ingredient, brand, category, not something one eats from a plate or cup),
a short visual description (improves image-text matching), a Hindi name, a typical serving, and typical nutrition
per 100 g. Nutrition here is a model estimate and is labelled so in the app; INDB rows replace it where they match.
Claude Sonnet 5.5 on Bedrock. usage: enrich.py dishes.json out.json"""
import concurrent.futures as cf, json, random, sys, threading, time
from anthropic import AnthropicBedrock

MODEL, PRICE = "us.anthropic.claude-sonnet-5-5", (2.2, 11.0)
client = AnthropicBedrock(aws_region="us-east-1")
usage, lock = [0, 0], threading.Lock()
SYSTEM = """You prepare a dish table for a food-logging app that recognises meals from photos.
For each numbered entry (a Wikidata item with its country of origin) return one JSON object:
{"i": <number>, "keep": true|false, "drop_reason": "" or one of "ingredient","category","brand","not_food","duplicate_of:<i>",
 "name": "<common English name for the dish, short>", "desc": "<what it looks like on a plate: 8-14 words, colours, shape, garnish>",
 "hi": "<the name in Devanagari as Hindi speakers would say it>", "serving_g": <typical single serving in grams>,
 "kcal": <per 100 g>, "protein_g": <per 100 g>, "carb_g": <per 100 g>, "fat_g": <per 100 g>, "fibre_g": <per 100 g>,
 "g_per_cm2": <grams per square cm of plate it covers as usually served: thin flatbread ~0.2, rice or curry ~0.8-1.2, a deep bowl ~2>,
 "piece_g": <grams of one piece if usually counted in pieces (idli, samosa, roti, momo), else null>,
 "ingredients": [{"name": "<main ingredient>", "share": <fraction of the dish weight>, "kcal": <per 100 g of that ingredient as cooked in the dish>}, ... up to 5, shares summing to about 1]}
keep=false for: raw single ingredients (flour, a spice, a cut of meat), generic categories ("flatbread", "stew") only
when a more specific entry would always be better, brands or products, cooking techniques, non-food items, and clear
duplicates of another entry in the same batch. Keep prepared dishes, breads, snacks, sweets, soups, salads and
drinks. Nutrition must be typical values for the usual recipe. Reply with a JSON array only."""

def call(content):
    for attempt in range(6):
        try:
            r = client.messages.create(model=MODEL, max_tokens=12000, thinking={"type": "between_tools"},
                                       system=SYSTEM, messages=[{"role": "user", "content": content}])
            with lock: usage[0] += r.usage.input_tokens; usage[1] += r.usage.output_tokens
            t = "".join(b.text for b in r.content if b.type == "text")
            return json.loads(t[t.find("["):t.rfind("]") + 1])
        except Exception as e:
            time.sleep(3 * (attempt + 1) + random.random())
    return []

dishes = json.load(open(sys.argv[1]))
batches = [list(range(i, min(i + 25, len(dishes)))) for i in range(0, len(dishes), 25)]
def job(b):
    lines = [f'{i}. {dishes[i]["name"]} ({", ".join(dishes[i]["countries"]) or "many countries"})' for i in b]
    return call("\n".join(lines))
res = {}
with cf.ThreadPoolExecutor(8) as ex:
    for n, out in enumerate(ex.map(job, batches)):
        for o in out:
            if isinstance(o, dict) and isinstance(o.get("i"), int) and 0 <= o["i"] < len(dishes): res[o["i"]] = o
        if n % 10 == 0: print(f"{n + 1}/{len(batches)} batches, {len(res)} entries, ${usage[0] / 1e6 * PRICE[0] + usage[1] / 1e6 * PRICE[1]:.2f}", flush=True)
merged = []
for i, d in enumerate(dishes):
    o = res.get(i)
    if o is None: continue
    d = dict(d); d.update({k: o.get(k) for k in ("keep", "drop_reason", "desc", "serving_g", "kcal", "protein_g", "carb_g", "fat_g", "fibre_g", "g_per_cm2", "piece_g", "ingredients")})
    d["wikidata_name"] = d["name"]; d["name"] = o.get("name") or d["name"]; d["hi"] = d.get("hi") or o.get("hi")
    merged.append(d)
json.dump(merged, open(sys.argv[2], "w"), ensure_ascii=False, indent=0)
print(f"{len(merged)}/{len(dishes)} enriched, kept {sum(1 for d in merged if d.get('keep'))}; "
      f"tokens in {usage[0]} out {usage[1]}, ${usage[0] / 1e6 * PRICE[0] + usage[1] / 1e6 * PRICE[1]:.2f}")
