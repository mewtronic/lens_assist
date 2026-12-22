"""Names and continents (P30) for every country-of-origin QID in the Wikidata rows. usage: countries.py ROWS_DIR OUT_JSON"""
import glob, json, sys, urllib.parse, urllib.request
qs = set()
for f in glob.glob(f"{sys.argv[1]}/rows_*.json"):
    for r in json.load(open(f)):
        if "country" in r: qs.add(r["country"]["value"].rsplit("/", 1)[-1])
CONT = {"Q48": "Asia", "Q46": "Europe", "Q15": "Africa", "Q49": "North America", "Q18": "South America", "Q538": "Oceania",
        "Q55643": "Oceania", "Q27611": "North America", "Q664609": "North America", "Q5401": "Europe", "Q7204": "Asia"}
q = """SELECT ?c ?name ?cont WHERE { VALUES ?c { %s } ?c rdfs:label ?name . FILTER(LANG(?name) = "en")
       OPTIONAL { ?c wdt:P30 ?cont } }""" % " ".join("wd:" + x for x in sorted(qs))
url = "https://query.wikidata.org/sparql"
req = urllib.request.Request(url, data=urllib.parse.urlencode({"query": q, "format": "json"}).encode(),
                             headers={"User-Agent": "food-list-builder/0.1 (hackathon research)", "Accept": "application/sparql-results+json"})
rows = json.loads(urllib.request.urlopen(req, timeout=180).read().decode("utf-8", "replace"), strict=False)["results"]["bindings"]
out = {}
for r in rows:
    c = r["c"]["value"].rsplit("/", 1)[-1]
    e = out.setdefault(c, {"name": r["name"]["value"], "continent": None})
    cont = CONT.get(r.get("cont", {}).get("value", "").rsplit("/", 1)[-1])
    if cont and not e["continent"]: e["continent"] = cont
json.dump(out, open(sys.argv[2], "w"), indent=0)
print(len(qs), "countries;", sum(1 for v in out.values() if v["continent"]), "with a continent")
