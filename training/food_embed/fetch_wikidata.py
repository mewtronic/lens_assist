"""Fetch candidate dishes from Wikidata (CC0): items that are dishes or foods, or of a dish type (dessert, bread, curry,
street food, ...), with English and Hindi labels, country of origin (P495) and Wikipedia coverage (sitelinks >= 3).
One query a minute: the query service was rate-limiting to 1 request/min during an outage. Writes rows_<type>.json in
the current folder, for countries.py and build_dishes.py. usage: (cd OUT_DIR && python fetch_wikidata.py)"""
import json, time, urllib.parse, urllib.request
JOBS = [  # (name, triple pattern for ?item)
 ("p279_dish", "?item wdt:P279 wd:Q746549"), ("p279_2_dish", "?item wdt:P279/wdt:P279 wd:Q746549"),
 ("p31_food", "?item wdt:P31 wd:Q2095"), ("p279_food", "?item wdt:P279 wd:Q2095"),
 ("dessert", "?item wdt:P279|wdt:P31 wd:Q182940"), ("bread", "?item wdt:P279|wdt:P31 wd:Q7802"),
 ("soup", "?item wdt:P279|wdt:P31 wd:Q41415"), ("sauce", "?item wdt:P279|wdt:P31 wd:Q178359"),
 ("salad", "?item wdt:P279|wdt:P31 wd:Q9266"), ("sandwich", "?item wdt:P279|wdt:P31 wd:Q28803"),
 ("pastry", "?item wdt:P279|wdt:P31 wd:Q13266"), ("cake", "?item wdt:P279|wdt:P31 wd:Q13276"),
 ("snack", "?item wdt:P279|wdt:P31 wd:Q749316"), ("street_food", "?item wdt:P279|wdt:P31 wd:Q1334738"),
 ("beverage", "?item wdt:P279|wdt:P31 wd:Q40050"), ("confectionery", "?item wdt:P279|wdt:P31 wd:Q2920963"),
 ("rice_dish", "?item wdt:P279|wdt:P31 wd:Q1520766"), ("noodle_dish", "?item wdt:P279|wdt:P31 wd:Q11518596"),
 ("curry", "?item wdt:P279|wdt:P31 wd:Q81799"), ("stew", "?item wdt:P279|wdt:P31 wd:Q177378"),
 ("dumpling", "?item wdt:P279|wdt:P31 wd:Q1351"), ("flatbread", "?item wdt:P279|wdt:P31 wd:Q666242"),
]
Q = """SELECT ?item ?en ?hi ?country ?links WHERE {
  %s . ?item wikibase:sitelinks ?links . FILTER(?links >= 3)
  ?item rdfs:label ?en . FILTER(LANG(?en) = "en")
  OPTIONAL { ?item rdfs:label ?hi . FILTER(LANG(?hi) = "hi") }
  OPTIONAL { ?item wdt:P495 ?country }
}"""
def run(q):
    url = "https://query.wikidata.org/sparql?" + urllib.parse.urlencode({"query": q, "format": "json"})
    req = urllib.request.Request(url, headers={"User-Agent": "food-list-builder/0.1 (hackathon research)", "Accept": "application/sparql-results+json"})
    return json.loads(urllib.request.urlopen(req, timeout=120).read().decode("utf-8", "replace"), strict=False)["results"]["bindings"]
for name, pat in JOBS:
    for attempt in range(3):
        time.sleep(65)
        try:
            r = run(Q % pat); json.dump(r, open(f"rows_{name}.json", "w")); print(name, len(r), flush=True); break
        except Exception as e:
            print(name, "FAILED", str(e)[:120], flush=True)
print("FETCH_DONE", flush=True)
