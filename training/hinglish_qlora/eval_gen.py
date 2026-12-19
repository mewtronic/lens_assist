"""On the Mac: answer held-out Hinglish messages with Gemma 4 E2B (4-bit), with or without the LoRA adapter."""
import json, sys, time
from mlx_lm import load, generate
from mlx_lm.sample_utils import make_sampler
d = json.load(open(sys.argv[1])); adapter = None if sys.argv[2] == "none" else sys.argv[2]; dst = sys.argv[3]
model, tok = load("mlx-community/gemma-4-e2b-it-4bit", adapter_path=adapter)
greedy = make_sampler(temp=0.0)
out, t0 = [], time.time()
for m in d["inputs"]:
    for mode in ("en", "hinglish"):
        user = f"NOTES (things the user told you):\n(none)\n\nConversation so far:\n(start)\n\nUser: {m}\n{d['hints'][mode]}"
        msgs = [{"role": "system", "content": d["persona"]}, {"role": "user", "content": user}]
        p = tok.apply_chat_template(msgs, add_generation_prompt=True, tokenize=False, enable_thinking=False)
        r = generate(model, tok, prompt=p, max_tokens=100, sampler=greedy, verbose=False)
        out.append({"input": m, "mode": mode, "reply": r.strip()})
json.dump(out, open(dst, "w"), ensure_ascii=False, indent=1)
print("generated", len(out), "replies in", round(time.time() - t0), "s", "adapter" if adapter else "base")
