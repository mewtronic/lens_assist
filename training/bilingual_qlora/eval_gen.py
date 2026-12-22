"""On the Mac: answer the held-out prompts (test.json) with Gemma 4 E2B 4-bit, base or with the adapter,
using the app's exact prompt. usage: eval_gen.py test.json ADAPTER_DIR|none out.json"""
import json, sys, time
from mlx_lm import load, generate
from mlx_lm.sample_utils import make_sampler
from common import PERSONA, app_prompt

tests, adapter, dst = json.load(open(sys.argv[1])), (None if sys.argv[2] == "none" else sys.argv[2]), sys.argv[3]
model, tok = load("mlx-community/gemma-4-e2b-it-4bit", adapter_path=adapter)
greedy = make_sampler(temp=0.0)
out, t0 = [], time.time()
for t in tests:
    msgs = [{"role": "system", "content": PERSONA},
            {"role": "user", "content": app_prompt(t["user"], t["lang"], t.get("notes", ()), t.get("history", ()))}]
    p = tok.apply_chat_template(msgs, add_generation_prompt=True, tokenize=False, enable_thinking=False)
    s = time.time()
    r = generate(model, tok, prompt=p, max_tokens=160, sampler=greedy, verbose=False).strip()
    # What the app shows: Assistant.streamAndSpeak drops a leading "Buddy:" and cuts at "User:".
    if r.startswith("Buddy:"):
        r = r[6:].strip()
    r = r.split("User:")[0].strip()
    out.append({**t, "reply": r, "secs": round(time.time() - s, 2)})
json.dump(out, open(dst, "w"), ensure_ascii=False, indent=1)
print("generated", len(out), "replies in", round(time.time() - t0), "s", "adapter" if adapter else "base")
