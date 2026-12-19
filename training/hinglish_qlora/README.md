# Hinglish QLoRA for the on-phone model (experiment, not shipped in the demo build)

**Data.** 700 real Hinglish user messages from [Abhishekcr448/Hinglish-Everyday-Conversations-1M](https://huggingface.co/datasets/Abhishekcr448/Hinglish-Everyday-Conversations-1M) (MIT). Claude Haiku 5.5 on Bedrock wrote one English and one Hinglish Buddy-style reply for each, because the dataset's own replies are peer chat ("arre yaar…"), not an assistant (`gen.py`). Teacher cost: ₹8.23. Prompts copy the app's on-phone prompt exactly (`Persona.local` + `Assistant.answerLocally`). That gives 1,307 training and 93 validation examples. A separate 60 messages are held out for testing.

**Training.** `mlx_lm.lora` on `mlx-community/gemma-4-e2b-it-4bit` (4-bit base, so QLoRA): rank 8, 8 layers, 3.4M trainable parameters, batch 4, lr 1e-4, prompt masked. Run on the EC2 M1 Mac and stopped at the step-160 checkpoint for time. Validation loss went from 4.72 to 1.41 (`train_log.txt`).

**Test** (`eval_gen.py`, `judge.py`, results in `../../evals/qlora_hinglish.json`). 30 held-out messages × {English reply, Hinglish reply}, greedy decoding, base vs adapter:

| | English replies: base | English replies: QLoRA | Hinglish replies: base | Hinglish replies: QLoRA |
|---|---|---|---|---|
| Reply in the requested language (rule check) | 100% | 100% | 77% | **100%** |
| Runaway / writes the user's next line | 0 | 0 | 0 | 0 |
| Blind pairwise judge (Claude Haiku 5.5) wins | 7 | **23** | 10 | **20** |
| Average reply length | 11.8 words | 30.0 words | 11.0 words | 31.5 words |

**Caveats.**
- Small sample (30 per mode).
- The judge is the same model family as the teacher, so it may prefer the teacher's style.
- Adapter replies are about 2.6× longer, which the judge may reward and which makes spoken answers slower (60 replies: 93 s vs 44 s).

**Next steps.**
- Train on shorter teacher replies.
- Use a different judge.
- Fuse the adapter into the vision-language checkpoint so the phone can load it.

It is not in the demo build.
