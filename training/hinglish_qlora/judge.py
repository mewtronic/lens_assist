"""Compare base vs QLoRA replies: language adherence (rule-based) and a blind pairwise judge (Claude Haiku 5.5)."""
import json, random, re, sys, concurrent.futures as cf
from anthropic import AnthropicBedrock
base, tuned, dst = json.load(open(sys.argv[1])), json.load(open(sys.argv[2])), sys.argv[3]
HI = set("hai hain ho hoon hun kya nahi nahin mein ka ki ke ko se aap aapka aapki aapko tum tu yaar bhi kar karo karti karta karna raha rahi rahe tha thi ek aur toh bas kuch accha achha acha theek thik haan ji mujhe mera meri tera tumhara kaise kab kahan kyun kyu wala wali abhi sab bahut zyada kitna kitne chahiye lagta lagti dekh dekho chalo batao bataungi sakti sakta hota hoti hoga hogi gaya gayi apna apni koi kaun yeh woh ye wo".split())
def hi_ratio(t):
    w = re.findall(r"[a-zA-Z']+", t.lower()); return sum(x in HI for x in w) / max(1, len(w))
def follows(r):
    if re.search(r"[\u0900-\u097F]", r["reply"]): return r["mode"] == "hindi"
    return hi_ratio(r["reply"]) < 0.12 if r["mode"] == "en" else hi_ratio(r["reply"]) >= 0.18
def runaway(r): return bool(re.search(r"\bUser\s*:", r["reply"])) or len(r["reply"].split()) > 60

client = AnthropicBedrock(aws_region="us-east-1")
J = """You judge two replies from a voice assistant called Buddy to the same user message (the user wrote in Hinglish).
The reply was supposed to be in {lang}, one or two short complete spoken sentences, directly answering the message, staying on topic, inventing no personal facts, and saying it needs the internet for live information.
Message: {msg}
Reply A: {a}
Reply B: {b}
Which reply is better overall? Answer with exactly one word: A, B or TIE."""
def judge(i):
    b, t = base[i], tuned[i]
    flip = random.Random(i).random() < 0.5
    a_, b_ = (t, b) if flip else (b, t)
    r = client.messages.create(model="us.anthropic.claude-haiku-5-5", max_tokens=5, thinking={"type": "disabled"},
        messages=[{"role": "user", "content": J.format(lang="English" if b["mode"] == "en" else "Hinglish (Roman-script Hindi-English mix)", msg=b["input"], a=a_["reply"], b=b_["reply"])}])
    v = "".join(x.text for x in r.content if x.type == "text").strip().upper()
    if v.startswith("TIE"): return "tie"
    if v.startswith("A"): return "tuned" if flip else "base"
    if v.startswith("B"): return "base" if flip else "tuned"
    return "tie"
with cf.ThreadPoolExecutor(16) as ex: verdicts = list(ex.map(judge, range(len(base))))
rep = {}
for mode in ("en", "hinglish"):
    idx = [i for i in range(len(base)) if base[i]["mode"] == mode]
    rep[mode] = {
        "n": len(idx),
        "language_followed": {"base": sum(follows(base[i]) for i in idx) / len(idx), "qlora": sum(follows(tuned[i]) for i in idx) / len(idx)},
        "runaway_or_too_long": {"base": sum(runaway(base[i]) for i in idx), "qlora": sum(runaway(tuned[i]) for i in idx)},
        "judge_wins": {"qlora": sum(verdicts[i] == "tuned" for i in idx), "base": sum(verdicts[i] == "base" for i in idx), "tie": sum(verdicts[i] == "tie" for i in idx)},
    }
rep["examples"] = [{"input": base[i]["input"], "mode": base[i]["mode"], "base": base[i]["reply"], "qlora": tuned[i]["reply"], "judge": verdicts[i]} for i in range(0, len(base), max(1, len(base) // 12))]
json.dump(rep, open(dst, "w"), ensure_ascii=False, indent=1)
print(json.dumps({k: v for k, v in rep.items() if k != "examples"}, indent=1))
