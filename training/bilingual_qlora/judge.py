"""Score base vs adapter replies on the held-out prompts.
Rule checks use the app's own language detector. The blind pairwise judge is Amazon Nova (a different model
family from the Claude teacher, so it doesn't just prefer the teacher's style).
usage: judge.py out_base.json out_qlora.json result.json"""
import json, random, re, sys, concurrent.futures as cf
import boto3
from common import detect

base, tuned, dst = json.load(open(sys.argv[1])), json.load(open(sys.argv[2])), sys.argv[3]
JUDGE = "us.amazon.nova-pro-v1:0"
brt = boto3.client("bedrock-runtime", region_name="us-east-1")


def lang_ok(r):
    want, got = r["lang"], detect(r["reply"])
    if want == "hi":
        return got == "hi"
    dev = bool(re.search("[\u0900-\u097F]", r["reply"]))
    return got == want and not dev


def runaway(r):
    return bool(re.search(r"\bUser\s*:", r["reply"])) or len(r["reply"].split()) > 60


LANG_NAME = {"en": "English", "hi": "Hindi in Devanagari script", "hinglish": "Hinglish (Roman-script Hindi-English mix)"}
J = """You judge two replies from Buddy, a voice assistant on an iPhone, to the same message. A good reply:
- is in {lang};
- is one or two short, complete spoken sentences that directly answer the last message and stay coherent with the conversation;
- uses NOTES for facts about the user and invents none; says it doesn't know when NOTES don't say;
- says it needs the internet for weather, news, prices or anything happening now;
- never asks for or repeats a PIN, OTP or password;
- is factually correct.
NOTES: {notes}
Conversation so far: {hist}
Last message: {msg}
Reply A: {a}
Reply B: {b}
Which reply is better? Answer with exactly one word: A, B or TIE."""


def judge(i):
    b, t = base[i], tuned[i]
    flip = random.Random(i).random() < 0.5
    a_, b_ = (t, b) if flip else (b, t)
    prompt = J.format(lang=LANG_NAME[b["lang"]], notes="; ".join(b.get("notes") or []) or "(none)",
                      hist=" | ".join(f"{h['role']}: {h['text']}" for h in b.get("history") or []) or "(start)",
                      msg=b["user"], a=a_["reply"], b=b_["reply"])
    for _ in range(4):
        try:
            r = brt.converse(modelId=JUDGE, messages=[{"role": "user", "content": [{"text": prompt}]}],
                             inferenceConfig={"maxTokens": 5, "temperature": 0})
            v = r["output"]["message"]["content"][0]["text"].strip().upper()
            break
        except Exception:
            v = "TIE"
    if v.startswith("TIE"):
        return "tie"
    if v.startswith("A"):
        return "tuned" if flip else "base"
    if v.startswith("B"):
        return "base" if flip else "tuned"
    return "tie"


with cf.ThreadPoolExecutor(12) as ex:
    verdicts = list(ex.map(judge, range(len(base))))


def summary(idx):
    n = len(idx)
    words = lambda rs: round(sum(len(r["reply"].split()) for r in rs) / max(1, len(rs)), 1)
    secs = lambda rs: round(sum(r.get("secs", 0) for r in rs) / max(1, len(rs)), 2)
    return {"n": n,
            "language_followed": {"base": round(sum(lang_ok(base[i]) for i in idx) / n, 3), "qlora": round(sum(lang_ok(tuned[i]) for i in idx) / n, 3)},
            "runaway_or_too_long": {"base": sum(runaway(base[i]) for i in idx), "qlora": sum(runaway(tuned[i]) for i in idx)},
            "avg_words": {"base": words([base[i] for i in idx]), "qlora": words([tuned[i] for i in idx])},
            "avg_seconds_on_mac": {"base": secs([base[i] for i in idx]), "qlora": secs([tuned[i] for i in idx])},
            "judge_wins": {"qlora": sum(verdicts[i] == "tuned" for i in idx), "base": sum(verdicts[i] == "base" for i in idx),
                           "tie": sum(verdicts[i] == "tie" for i in idx)}}


rep = {"judge": JUDGE, "decoding": "greedy, max 160 tokens, app prompt"}
for lang in ("en", "hi", "hinglish"):
    rep[lang] = summary([i for i in range(len(base)) if base[i]["lang"] == lang])
rep["scenarios"] = summary([i for i in range(len(base)) if base[i]["src"].startswith("scenario")])
rep["all"] = summary(list(range(len(base))))
rep["examples"] = [{"user": base[i]["user"], "lang": base[i]["lang"], "src": base[i]["src"], "base": base[i]["reply"],
                    "qlora": tuned[i]["reply"], "judge": verdicts[i]} for i in range(0, len(base), max(1, len(base) // 16))]
json.dump(rep, open(dst, "w"), ensure_ascii=False, indent=1)
print(json.dumps({k: v for k, v in rep.items() if k != "examples"}, indent=1, ensure_ascii=False))
