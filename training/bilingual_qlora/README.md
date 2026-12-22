# Hindi + English + Hinglish QLoRA for Buddy's on-phone chat

**Goal.** Make the on-phone model (Gemma 4 E2B, 4-bit) answer like Buddy in whatever language the user speaks: short, spoken, coherent with the conversation and NOTES, honest about what it doesn't know, and safe with PINs and OTPs. It must fit the iPhone's memory budget.

## Method

**Why QLoRA, and why this way.**
- The adapter is trained against the exact 4-bit checkpoint the phone runs (`mlx-community/gemma-4-e2b-it-4bit`), so there's no precision mismatch between training and use.
- mlx-swift-lm 3.33 loads `mlx_lm` adapters at runtime (`LoRAContainer.from(directory:)`, then `model.load(adapter:)`). The app ships the adapter, about 50 MB, in its bundle and attaches it to the Gemma it already uses for chat and vision.
- Nothing extra is downloaded and there's no second model in memory. A fused 2.6–3.5 GB copy would double the download and break the shared chat+vision model.

**Prompts** (`gen.py`):
- **Real user messages.**
  - [sarvamai/samvaad-hi-v1](https://huggingface.co/datasets/sarvamai/samvaad-hi-v1) (Apache-2.0): 900 Hindi, 600 English and 450 Hinglish first turns.
  - [Abhishekcr448/Hinglish-Everyday-Conversations-1M](https://huggingface.co/datasets/Abhishekcr448/Hinglish-Everyday-Conversations-1M) (MIT): 350 casual Hinglish turns.
  - Messages that ask for a particular language ("…in Hindi") are dropped, because the app decides the reply language itself.
- **Scenarios Buddy must get right**, written by the teacher in all three languages: 279 prompts with NOTES and conversation history where needed, covering:
  - eyewear and eye care;
  - Indian food and nutrition;
  - recalling NOTES;
  - personal facts not in NOTES;
  - follow-ups that need the history;
  - live information (needs the internet);
  - PIN and OTP;
  - small talk;
  - quick how-tos.

**Replies.**
- The teacher, Claude Sonnet 5.5 on Bedrock (thinking off), sees the exact prompt the phone builds (`common.py` mirrors `Persona.local`, `languageHint` and `Assistant.answerLocally`; this is checked against the Swift source) and writes the reply Buddy should speak.
- Every reply is checked with the app's own `LanguageDetector`, ported to Python, plus length limits and a no-markdown/emoji rule. Failures are regenerated up to 3 times, then dropped.
- **Result:** 2,375 training and 125 validation examples, plus 195 held-out test prompts (50 per language from samvaad and 45 scenarios). Teacher cost: $8.47.

**Training** (`lora.yaml`, `mlx_lm.lora` on an EC2 M1 Mac):
- LoRA rank 16, scale 20, dropout 0.05, on the last 16 of 35 decoder layers; 12.7M trainable parameters.
- The adapted parts are pinned to `q/k/v/o_proj` and `gate/up/down_proj`, so the phone adapts exactly the same modules. Gemma 4's KV-shared layers have no k/v projections, and both sides skip them.
- Loss only on Buddy's replies (prompt masked).
- Batch 4, 700 steps, cosine learning rate from 1e-4 with warm-up, gradient checkpointing.

**Evaluation** (`eval_gen.py`, `judge.py`):
- Base vs adapter on the 195 held-out prompts, greedy decoding, the app's prompt and post-processing.
- **Rule checks:** reply in the requested language (by the app's detector), runaway or overlong replies, length, and seconds per reply.
- **Blind pairwise judge:** Amazon Nova Pro, a different model family from the Claude teacher, with the order randomised.

## Results

**Training.** Validation loss went 5.42 (start) → 1.68 (step 100) → 1.49 (300) → **1.35 (500)** → 1.38 (600) → 1.51 (700). Late steps over-fit, so the app ships the step-500 checkpoint: 50.9 MB, 160 LoRA tensors on the last 16 layers. Its keys match what mlx-swift-lm's loader expects.

**Held-out test** (195 prompts the adapter never saw, greedy decoding, the app's prompt). Full results and examples are in [`../../evals/qlora_bilingual.json`](../../evals/qlora_bilingual.json).

| Prompts | n | Replies in the right language (base → adapter) | Words per reply (base → adapter) | Blind judge (adapter–base) |
|---|---|---|---|---|
| Hindi | 63 | 100% → 100% | 15.8 → 31.3 | 54–9 |
| English | 67 | 100% → 100% | 14.1 → 29.9 | 44–23 |
| Hinglish | 65 | **43% → 100%** | 12.7 → 27.2 | 57–8 |
| Buddy scenarios (subset of the above) | 45 | 89% → 100% | 12.8 → 25.6 | 33–12 |
| **All** | 195 | **81% → 100%** | 14.2 → 29.5 | **155–40** |

No reply from either model ran away or broke the length limit.

**What changed.**
- **Hinglish.** The base model answered Hinglish in Hindi or English more than half the time. The adapter always answered in Hinglish.
- **Hindi.** The base model often opened with filler and then said nothing, for example "मैं बताती हूँ कि …" followed by a restatement of the question. The adapter answers the question.
- **Unknowns.** The adapter says it is unsure and offers to look it up online, instead of a flat "I have no information". This is Buddy's online-when-needed behaviour.

**Caveats (read before trusting the win rate).**
- Adapter replies are about twice as long: 29.5 words against 14.2, still inside Buddy's spoken limits. LLM judges tend to prefer longer answers, so part of the 155–40 may be length.
- English shows the smallest margin, 44–23.
- The adapter answers more often instead of deflecting, and some answers contain shaky facts or a malformed word (for example "ई-गिविंग"). It makes the small on-phone model more fluent; it does not make it know more.
- Seconds per reply aren't comparable between the two runs: the adapter run shared the M1 GPU with an image-model training job.
- One judge model (Amazon Nova Pro, a different family from the teacher) and one run. No human rating.

