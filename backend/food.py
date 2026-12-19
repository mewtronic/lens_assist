"""Photo -> food log (route FOOD).

The vision model only does what a camera can: find each item, name it, and
estimate its weight from scale clues. Every nutrient number then comes from the
shared tables: the Indian Nutrient Databank (INDB) CSV for Indian dishes, and
USDA-style per-100 g values for food that isn't in INDB (marked "estimate").
"""

import csv
import json
import os
import re
import time

HERE = os.path.dirname(os.path.abspath(__file__))
CSV_PATH = os.environ.get("INDB_CSV", os.path.join(HERE, "indian_dishes_nutrition_per100g.csv"))
NUTRIENTS = ["kcal", "protein_g", "carb_g", "fat_g", "fibre_g", "free_sugar_g", "sodium_mg", "potassium_mg",
             "calcium_mg", "iron_mg", "zinc_mg", "vit_c_mg", "vit_a_ug", "folate_ug"]

INDB: dict[str, dict] = {}
if os.path.exists(CSV_PATH):
    with open(CSV_PATH, newline="", encoding="utf-8") as f:
        for row in csv.DictReader(f):
            INDB[row["food_code"]] = row


def _num(x):
    try:
        return float(x)
    except (TypeError, ValueError):
        return None


def _catalogue() -> str:
    lines = []
    for code, r in INDB.items():
        serving = f"{r['serving_unit']} {float(r['serving_g']):.0f}g" if r.get("serving_g") else "per100g"
        lines.append(f"{code}|{r['dish']}|{serving}")
    return "\n".join(lines)


FOOD_PROMPT = """You turn one photo from camera glasses (a single camera, no depth sensor) into a food log.

For every distinct item on the plate or table:
1. Name it. If it is in the INDB list below, give its code; pick the closest dish if the exact one is missing (dal fry for dal tadka). For food not in INDB, set code to null and give typical per-100 g values (USDA FoodData Central style).
2. Estimate the grams served. A photo shows area, not weight, so reason from scale:
   - Known sizes: steel katori rim 8-9 cm, holds about 150 g of dal or sabzi when full; thali 28-30 cm; dinner plate 25-27 cm; quarter plate 18-20 cm; tablespoon 15 ml; roti 15-18 cm across, 30-40 g; phone 15 cm; adult hand 18 cm.
   - Bowls: judge depth from the rim and the visible inner wall, then how full it is.
   - Countable food (roti, idli, puri, samosa, momos): count pieces and use the piece weight.
   - Hidden food (pieces under gravy, stuffed parantha, dumpling filling): use the INDB typical serving as the prior.
   - Use INDB serving sizes as priors and say what you used.
3. Give grams_low and grams_high: an honest range. Narrow when the portion is clear, wide when depth or hidden food makes it unclear.
4. Oil and ghee: judge home-style or restaurant-style. For restaurant-style gravies, fried or buttery food, set extra_oil_g to the oil you think was added beyond a home recipe (usually 0-15 g); otherwise 0.

Ask at most ONE question, and only if its answer would change the meal's calories by more than 15%, for example "Full katori or half?" or "Home-cooked or restaurant?". Otherwise question is null.

Keep every text field short. Give per100g only when code is null. Reply with JSON only, no prose:
{"items":[{"name":"Dal tadka","code":"ASC123 or null","count":null,"grams":150,"grams_low":120,"grams_high":180,
"confidence":0.8,"extra_oil_g":0,"how":"katori, 3/4 full (max 8 words)",
"per100g":null or {"kcal":0,"protein_g":0,"carb_g":0,"fat_g":0,"fibre_g":0,"sodium_mg":0,"calcium_mg":0,"iron_mg":0,"vit_c_mg":0}}],
"cuisine":"indian|global|mixed","setting":"home|restaurant|unknown","scale_clues":"what you measured against",
"question":null or {"text":"Full katori or half?","item":0,"options":[{"label":"Full","grams_factor":1.0,"oil_g":0},{"label":"Half","grams_factor":0.5,"oil_g":0}]}}

INDB list (code|dish|typical serving):
"""


def _quantize(g: float) -> float:
    """Round to 5 g under 100 g and 10 g above: the same plate photographed twice should log the same."""
    step = 5 if g < 100 else 10
    return max(step, round(g / step) * step)


def _extract_json(text: str) -> dict:
    m = re.search(r"\{.*\}", text, re.S)
    if not m:
        raise ValueError("no JSON in model reply")
    return json.loads(m.group(0))


def per100_for(item: dict) -> tuple[dict, str, str]:
    code = item.get("code")
    if code and code in INDB:
        r = INDB[code]
        return {k: _num(r.get(k)) for k in NUTRIENTS}, "INDB", r["dish"]
    est = item.get("per100g") or {}
    return {k: _num(est.get(k)) for k in NUTRIENTS}, "estimate (USDA-style)", item.get("name", "?")


def analyse(client, model: str, image_b64: str, hints: str = "") -> dict:
    t0 = time.time()
    user = [{"type": "image", "source": {"type": "base64", "media_type": "image/jpeg", "data": image_b64}},
            {"type": "text", "text": ("User notes: " + hints + "\n" if hints else "") + "Log this meal. JSON only."}]
    system = [{"type": "text", "text": FOOD_PROMPT + _catalogue(), "cache_control": {"type": "ephemeral"}}]
    # Thinking off for speed. Sonnet 5.5 spells that "between_tools"; Haiku 5.5 accepts "disabled".
    thinking = {"type": "between_tools"} if "sonnet-5-5" in model else {"type": "disabled"}
    r = client.messages.create(model=model, max_tokens=1500, system=system,
                               messages=[{"role": "user", "content": user}], thinking=thinking)
    text = "".join(b.text for b in r.content if b.type == "text")
    data = _extract_json(text)
    items = []
    for it in data.get("items", []):
        per100, source, table_name = per100_for(it)
        g = _quantize(float(it.get("grams") or 0) or 100)
        lo = _quantize(float(it.get("grams_low") or g * 0.8))
        hi = _quantize(float(it.get("grams_high") or g * 1.2))
        lo, hi = min(lo, g), max(hi, g)
        items.append({"name": it.get("name") or table_name, "table_name": table_name, "code": it.get("code") if source == "INDB" else None,
                      "source": source, "grams": g, "grams_low": lo, "grams_high": hi,
                      "count": it.get("count"), "confidence": float(it.get("confidence") or 0.5),
                      "extra_oil_g": float(it.get("extra_oil_g") or 0), "how": it.get("how", ""), "per100g": per100})
    question = _useful_question(data.get("question"), items)
    usage = r.usage
    cached = getattr(usage, "cache_read_input_tokens", 0) or 0
    written = getattr(usage, "cache_creation_input_tokens", 0) or 0
    return {"items": items, "question": question, "setting": data.get("setting", "unknown"),
            "cuisine": data.get("cuisine", ""), "scale_clues": data.get("scale_clues", ""),
            "input_tokens": usage.input_tokens, "cached_tokens": cached, "cache_write_tokens": written,
            "output_tokens": usage.output_tokens, "model_ms": int((time.time() - t0) * 1000)}


def totals(items: list[dict]) -> dict:
    """Meal totals with a calorie range from the gram ranges."""
    out = {k: 0.0 for k in NUTRIENTS}
    lo = hi = 0.0
    for it in items:
        p = it["per100g"]
        for k in NUTRIENTS:
            if p.get(k) is not None:
                out[k] += p[k] * it["grams"] / 100
        oil = it.get("extra_oil_g", 0)
        out["fat_g"] += oil
        out["kcal"] += oil * 9
        kcal100 = p.get("kcal") or 0
        lo += kcal100 * it["grams_low"] / 100 + oil * 9
        hi += kcal100 * it["grams_high"] / 100 + oil * 9
    out = {k: round(v, 1) for k, v in out.items()}
    out["kcal_low"], out["kcal_high"] = round(lo), round(hi)
    return out


def _useful_question(q, items: list[dict]):
    """Keep the model's question only if some answer moves the meal's calories by 15% or more."""
    if not isinstance(q, dict) or not q.get("options") or not items:
        return None
    base = totals(items)["kcal"] or 1
    idx = q.get("item") if isinstance(q.get("item"), int) and 0 <= q.get("item") < len(items) else 0
    swing = 0.0
    for opt in q["options"]:
        trial = [dict(it) for it in items]
        it = trial[idx]
        f = float(opt.get("grams_factor") or 1)
        it["grams"], it["grams_low"], it["grams_high"] = it["grams"] * f, it["grams_low"] * f, it["grams_high"] * f
        it["extra_oil_g"] = it.get("extra_oil_g", 0) + float(opt.get("oil_g") or 0)
        swing = max(swing, abs(totals(trial)["kcal"] - base) / base)
    if swing < 0.15:
        return None
    q["item"] = idx
    return q
