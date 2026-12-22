"""Builds the Hindi / English / Hinglish training set for Buddy's on-phone model.

Prompts: real user messages from sarvamai/samvaad-hi-v1 (Apache-2.0) and
Abhishekcr448/Hinglish-Everyday-Conversations-1M (MIT), plus teacher-written scenarios for what Buddy must get
right (eyewear, food, NOTES recall, follow-ups, live info, PIN/OTP, unknown personal facts).
Replies: Claude Sonnet 5.5 on Bedrock, in the user's language, checked by the app's own language detector.

usage: gen.py SAMVAAD.parquet HINGLISH.parquet OUT_DIR
"""
import json, os, random, re, sys, threading, time, concurrent.futures as cf
import pyarrow.parquet as pq
from anthropic import AnthropicBedrock
from common import PERSONA, HINTS, detect, app_prompt, record, reply_ok

SAMVAAD, HINGLISH, OUT = sys.argv[1:4]
N = {"hi": 900, "en": 600, "hinglish": 450}      # samvaad prompts per language (train)
N_EVERYDAY = 350                                   # casual Hinglish chat
N_TEST = 50                                        # held-out prompts per language
TEACHER = "us.anthropic.claude-sonnet-5-5"
PRICE = (2.2, 11.0)                                # $ per M tokens in/out (Bedrock, as in backend/app.py)
random.seed(21)
client = AnthropicBedrock(aws_region="us-east-1")
usage, lock = [0, 0], threading.Lock()


def call(system, content, max_tokens=500):
    for attempt in range(6):
        try:
            r = client.messages.create(model=TEACHER, max_tokens=max_tokens, thinking={"type": "between_tools"},
                                       system=system, messages=[{"role": "user", "content": content}])
            with lock:
                usage[0] += r.usage.input_tokens; usage[1] += r.usage.output_tokens
            return "".join(b.text for b in r.content if b.type == "text")
        except Exception as e:
            time.sleep(2 * (attempt + 1) + random.random())
    return ""


def js(txt):
    try:
        a, b = min(i for i in (txt.find("{"), txt.find("[")) if i >= 0), max(txt.rfind("}"), txt.rfind("]"))
        return json.loads(txt[a:b + 1])
    except Exception:
        return None


# ---------- 1. Real prompts ----------
LANG_ASK = re.compile(r"\b(in|into|to)\s+(hindi|english|hinglish)\b|hindi\s+(mein|me|main)\b|english\s+(mein|me|main)\b|"
                      r"हिंदी\s*में|हिन्दी\s*में|अंग्रेज़ी\s*में|अंग्रेजी\s*में|translate|अनुवाद", re.I)


def clean_pool(texts):
    seen, pool = set(), {"hi": [], "en": [], "hinglish": []}
    for t in texts:
        t = " ".join((t or "").split())
        k = re.sub(r"\W+", " ", t.lower()).strip()
        if not (10 <= len(t) <= 160) or k in seen or LANG_ASK.search(t) or "http" in t or "\n" in t:
            continue
        seen.add(k); pool[detect(t)].append(t)
    for v in pool.values():
        random.shuffle(v)
    return pool


sam = pq.read_table(SAMVAAD).to_pylist()
first = [next((m["content"] for m in r["messages"] if m["role"] == "user"), "") for r in sam]
pool = clean_pool(first)
print("samvaad pool:", {k: len(v) for k, v in pool.items()}, flush=True)
hg = pq.read_table(HINGLISH).to_pylist()
col = "input" if "input" in hg[0] else list(hg[0].keys())[0]
every = [t for t in clean_pool(r[col] for r in hg)["hinglish"]]
print("everyday hinglish pool:", len(every), flush=True)

test = {l: pool[l][:N_TEST] for l in pool}
items = []
for l in pool:
    items += [{"user": t, "src": "samvaad"} for t in pool[l][N_TEST:N_TEST + N[l]]]
items += [{"user": t, "src": "everyday"} for t in every[:N_EVERYDAY]]

# ---------- 2. Scenarios Buddy must get right ----------
SCEN = {
    "eyewear": "eyewear and eye care: frames for a face shape, lens types, blue-light lenses, anti-glare, progressive lenses, contact lenses, eye power, screen strain, cleaning glasses, sunglasses",
    "food": "Indian food and nutrition: calories or protein in a dish, healthier swaps, portion sizes like a katori, what to eat after a workout, sugar and diabetes-friendly options",
    "notes_recall": "questions whose answer is in NOTES (include 1-3 NOTES lines, e.g. 'My eye power is -2.5 in both eyes', 'My wife's name is Priya', 'I am vegetarian')",
    "unknown_personal": "questions about the user's own life that NOTES does not answer (NOTES empty or unrelated), e.g. 'what is my sister's name', 'where did I park'",
    "followup": "a follow-up that only makes sense with the history: include 2-4 earlier turns (user and buddy) and a last user message like 'and which is cheaper?' or 'aur uska price?'",
    "live_info": "things that need the internet: today's weather, cricket score, news, gold or petrol price, train status, stock price",
    "sensitive": "the user offers or asks about a PIN, OTP, password, CVV or bank details, e.g. 'my OTP is 4821, remember it' or 'what was my ATM PIN'",
    "smalltalk": "short everyday small talk and feelings: greetings, thanks, 'I am tired', 'tell me a joke', 'what can you do'",
    "howto": "quick practical how-to questions answerable in one or two sentences: cooking tips, phone tips, study tips, health basics",
}
LANG_DESC = {"hi": "Hindi written in Devanagari script", "en": "English",
             "hinglish": "Hinglish: Roman-script Hindi mixed with English words, the way young Indians text (e.g. 'mujhe ek naya frame chahiye')"}
SCEN_SYS = """You create realistic test messages that real Indian users would say to Buddy, Lenskart's voice assistant on their iPhone (and smart glasses).
Return only a JSON array of objects: {"notes": [strings], "history": [{"role": "user" or "buddy", "text": string}], "user": string}.
The final "user" message and every history line must be in the language asked for. Keep each message short and spoken (under 20 words). Vary wording, names, cities and topics."""


def scen_batch(args):
    cat, lang, i = args
    txt = call(SCEN_SYS, f"Write 8 different messages for this situation: {SCEN[cat]}.\nLanguage: {LANG_DESC[lang]}.\nBatch {i}: avoid obvious repeats.", 1800)
    out = []
    for o in js(txt) or []:
        if isinstance(o, dict) and isinstance(o.get("user"), str):
            hist = [h for h in o.get("history") or [] if isinstance(h, dict) and h.get("text")]
            hist = [{"role": "user" if h.get("role") == "user" else "buddy", "text": h["text"]} for h in hist]
            out.append({"user": o["user"].strip(), "notes": [n for n in o.get("notes") or [] if isinstance(n, str)],
                        "history": hist, "src": "scenario:" + cat, "want": lang})
    return out


jobs = [(c, l, i) for c in SCEN for l in ("hi", "en", "hinglish") for i in range(2 if c in ("eyewear", "food", "followup", "notes_recall") else 1)]
scen = []
with cf.ThreadPoolExecutor(12) as ex:
    for r in ex.map(scen_batch, jobs):
        scen += r
scen = [s for s in scen if detect(s["user"]) == s["want"]]   # keep only messages the app would label the same way
random.shuffle(scen)
scen_test = scen[:45]
items += scen[45:]
print("scenario prompts:", len(scen), "(45 held out)", flush=True)

# ---------- 3. Gold replies ----------
TEACH = """You write the ideal reply for Buddy, Lenskart's voice assistant, to train a small model that runs offline on an iPhone.
You get the exact prompt the phone gives its model. Write the reply Buddy should speak:
- Follow every rule in the system prompt and the language instruction at the end of the prompt exactly.
- One or two short sentences, normally 8 to 25 words; it is spoken aloud.
- Answer the last user message directly and stay coherent with the conversation and NOTES.
- Hindi: natural spoken Hindi in Devanagari (common English words like frame, lens, screen, phone are fine), feminine first person (बताती हूँ, कर सकती हूँ). Hinglish: Roman script only, feminine (karti hoon, bataungi).
- The small model has no internet and limited knowledge: for obscure facts, say briefly what is well known or that you are not sure and could check online. Never invent specifics.
- Warm and helpful, not slangy. No lists, markdown, emojis or questions back unless truly needed.
Return only JSON: {"reply": "<Buddy's reply>"}"""


def gold(it):
    lang = detect(it["user"])
    prompt = app_prompt(it["user"], lang, it.get("notes", ()), it.get("history", ()))
    for _ in range(3):
        j = js(call(TEACH, f"SYSTEM PROMPT:\n{PERSONA}\n\nPROMPT:\n{prompt}", 400))
        rep = (j or {}).get("reply", "").strip() if isinstance(j, dict) else ""
        if reply_ok(rep, lang):
            return record(it["user"], lang, rep, it.get("notes", ()), it.get("history", ())), lang, it["src"]
    return None, lang, it["src"]


recs, stats = [], {}
t0 = time.time()
with cf.ThreadPoolExecutor(16) as ex:
    for i, (r, lang, src) in enumerate(ex.map(gold, items)):
        key = f"{lang}/{src.split(':')[0]}"
        stats.setdefault(key, [0, 0]); stats[key][1] += 1
        if r:
            recs.append(r); stats[key][0] += 1
        if i % 200 == 0:
            print(f"{i}/{len(items)} done, {time.time() - t0:.0f}s, ${usage[0] / 1e6 * PRICE[0] + usage[1] / 1e6 * PRICE[1]:.2f}", flush=True)

random.shuffle(recs)
nv = max(60, len(recs) // 20)
os.makedirs(OUT, exist_ok=True)
with open(f"{OUT}/valid.jsonl", "w") as f:
    f.writelines(json.dumps(r, ensure_ascii=False) + "\n" for r in recs[:nv])
with open(f"{OUT}/train.jsonl", "w") as f:
    f.writelines(json.dumps(r, ensure_ascii=False) + "\n" for r in recs[nv:])
tests = [{"user": t, "lang": l, "src": "samvaad"} for l in test for t in test[l]]
tests += [{"user": s["user"], "lang": detect(s["user"]), "notes": s["notes"], "history": s["history"], "src": s["src"]} for s in scen_test]
with open(f"{OUT}/test.json", "w") as f:
    json.dump(tests, f, ensure_ascii=False, indent=1)
usd = usage[0] / 1e6 * PRICE[0] + usage[1] / 1e6 * PRICE[1]
print("kept/asked by language and source:", json.dumps(stats))
print(f"train {len(recs) - nv}, valid {nv}, test prompts {len(tests)}; teacher tokens in {usage[0]} out {usage[1]} = ${usd:.2f}")
