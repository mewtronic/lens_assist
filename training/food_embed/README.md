# About 3,100 dishes on the phone: dish list, matcher and evaluation

**Goal.** The food log should name the common dishes of the world's main cuisines, not only the 25 Indian dishes we have training photos for, and give each component's grams, calories and main ingredients. All of it runs on the phone, offline.

## How it works

1. **Dish list** (`fetch_wikidata.py` → `countries.py` → `build_dishes.py`).
   - Dishes come from Wikidata (CC0): items that are an instance or subclass of dish or food, plus types such as dessert, bread, soup, curry, street food and rice dish, with their country of origin and how many Wikipedias cover them.
   - Wikidata's query service was rate-limiting to 1 query a minute during an outage, so the fetch retries.
   - Countries are grouped by continent. The top cuisines of each continent by coverage are chosen: 22 in Asia, 15 in Europe, 12 in Africa, 9 in North America, 7 in South America and 3 in Oceania. Pakistan, Bangladesh, Sri Lanka, Nepal, Ethiopia, Kenya, Lebanon, Portugal and a few others are forced in.
   - Each country gets a share of the list by coverage (India at least 400 candidates). Well-known dishes from anywhere fill the rest.
   - Wikidata's continent is fixed by hand for a few entries (for example Ottoman Empire, Turkey, Egypt, Russia).
2. **Enrichment** (`enrich.py`, Claude Sonnet 5.5 on Bedrock, about $12 for 3,400 candidates).
   - The model drops non-dishes (ingredients, brands, drinks that are not food) and writes, for each dish:
     - a short visual description;
     - a Hindi name;
     - a typical serving in grams;
     - kcal, protein, carbohydrate, fat and fibre per 100 g;
     - grams per cm² of plate area and the weight of one piece;
     - up to 5 main ingredients, each with its weight share and kcal per 100 g.
   - These are **typical-recipe estimates**, and the app labels them "estimate". For South Asian dishes the app uses INDB rows when it finds one.
3. **Alignment** (`align.py`). The 25 Indian classes and the 101 Food-101 classes are matched to their dish-list entries; aliases such as hamburger/burger are merged. 49 photo classes that were missing were added and enriched. Result: **3,096 dishes**, 122 of them with training photos.
4. **Dish vectors** (`embed_text.py`, `make_app_files.py`).
   - Each dish is the average of 3 MobileCLIP-S2 text embeddings: "a photo of {name}, a type of food.", "a photo of {name}: {description}" and one naming its country.
   - The 122 dishes with photos also get a photo prototype: the mean image embedding of their training photos. It's added with a weight `a` and offset `b`: `s = x·t + a(x·p − b)`. Without the offset, photo-photo similarity (about 0.5–0.9) swamps photo-text similarity (about 0.2–0.35), and dishes with photos win every time.
   - `a`, `b` and the softmax scale are chosen on held-out *training* photos (20% split), not the test set.
   - The app gets `dishes.json` (1.2 MB) and `dish_vectors.bin` (3,096 × 512 FP16, 3.2 MB).
5. **On the phone** (`ios/Buddy/FoodVision.swift`).
   - Each SAM food region is embedded by Apple's Core ML MobileCLIP-S2 image encoder (FP16). It agrees with the OpenCLIP model used here at cosine 0.997–0.999 (`coreml_parity.py`).
   - The region is scored against all 3,096 dish vectors with one `vDSP_mmul`, about 1.6 M multiply-adds.
   - The fine-tuned classifier (`../food_classifier`) decides when it is at least 30% sure. This threshold was chosen on validation photos (`val_embed.py`, `evaluate.py`); otherwise the matcher decides. The app says "sure" only when the two agree or the classifier is at least 50% sure.

## Results (`../../evals/dish_matcher.json`)

All accuracies are in the **full 3,096-dish label space**: a prediction counts only if it is exactly the right entry.

| Test photos | Text only (zero-shot) | + photo prototypes |
|---|---|---|
| Indian dishes, 1,574 held-out photos, 25 classes | 63.5% top-1, 88.1% top-5 | **70.3%** top-1, 84.5% top-5 |
| Food-101 official test, 25,250 photos, 101 classes | 58.9% top-1, 82.3% top-5 | **63.3%** top-1, 82.7% top-5 |

- **Where the errors go.** The same text vectors score **88.5%** on the standard 101-way Food-101 zero-shot test; the 3,096-way test is much harder. 94.5% of the errors pick a dish that has no training photos.
  - The most common ones are variants of the right dish: Mussels → Mussels marinière (97 photos), Chicken quesadilla → Quesadilla (96), Ramen → Kagoshima ramen (89), Sushi → California roll (60), Steak → Ribeye steak (51).
  - Others are real mistakes: Lasagna → Parmigiana (87), Foie gras → Hare à la royale (74).
- **Prototypes help without hurting dishes that have no photos.** In the held-out study only half of the Food-101 classes got prototypes. Those rose from 57% to 66%; the text-only half stayed at 60%. With no offset (b = 0), any useful weight pushed the text-only half to 0–1% on held-out photos. This is why the offset exists.
- **Combined with the fine-tuned classifier** (ConvNeXt-Tiny, 122 dishes, rule chosen on validation photos): **91.0%** Indian and **73.4%** Food-101 top-1 over all 3,096 dishes. The classifier alone, on these photos of its own dishes: 92.2% and 73.4%. See `../food_classifier/README.md`.

## Limits
- Nutrition for dishes outside INDB is a model estimate of a typical recipe, not a measured value.
- Wikidata's "country of origin" is sometimes debatable; for example, ramen is listed under China.
- Food-101 photos are used for training and prototypes only and are not redistributed.

## Files
`fetch_wikidata.py`, `build_dishes.py`, `countries.py`, `enrich.py`, `align.py`, `embed_images.py`, `embed_text.py`, `val_embed.py`, `specialist_preds.py`, `evaluate.py`, `make_app_files.py`, `coreml_parity.py`, `food101_names.txt`, `dishes_final.json` (the enriched list the app files are made from).
