# Submission draft (Lenskart Vision Hack, AI + Hardware, AI Engineer)

**Project name:** Buddy: one assistant for your glasses, online or offline

**Who it's for:** People who wear Lenskart glasses and want help through the day without handing their private life to the cloud. That means quick questions in Hindi, English or Hinglish, logging meals with a look, and walking out of a meeting with the notes already written.

**What it is:** A native iPhone app with three jobs on one set of on-phone models.
- **Voice assistant:** speech-to-text (Apple's on-device recogniser, or WhisperKit) and a language model (Gemma 4 E2B, MLX, which also does vision) run on the iPhone. It understands Hindi, English and Hinglish and answers in the user's language, helped by a Hindi/English/Hinglish QLoRA adapter trained for the on-phone model (100% of held-out replies in the right language, against 81% before). A router sends only live-information or hard-reasoning turns to Claude on AWS Bedrock. Every cloud call is logged with its cost.
- **Food log from one photo:** on the phone, SAM 2.1 cuts the photo into regions, Apple's scene classifier drops what isn't food, and each item is named from about 3,100 common dishes from every continent. Naming uses a MobileCLIP matcher plus a ConvNeXt-Tiny fine-tuned with camera-style augmentation on 122 photographed dishes. Grams come from the area on the plate, scaled by a bank card or the plate, with a range. Calories are shown per item and per main ingredient. Unrecognised food goes to the on-phone vision model (Gemma 4 E2B), or to Claude Sonnet 5.5 when the user chooses and is online. Nutrition comes from the INDB table where it has the dish; other dishes show typical values marked "estimate". The app asks at most one question, takes one-tap or voice corrections, learns the size of your katori, and shows day totals, weekly trends and specific insights.
- **Meeting notes, fully offline:** live words on screen, video and audio recorded as separate files, who-said-what (SpeakerKit's pyannote models compiled to Core ML and shipped inside the app), summary, decisions and action items with owners and dates. All of it is checked against the transcript, in airplane mode.

**Why it beats what people do today:**
- Assistants either work only online, or work offline but forget everything and guess. Buddy answers on the phone first, keeps context across online/offline switches, and says "I don't know" for things it was never told.
- A PIN or OTP never leaves the phone: it is redacted on the phone, and the server refuses (HTTP 422) if one ever gets through.
- A 15-turn chat costs a few paise, not rupees, against a ₹1 budget the app enforces.
- Food logging becomes one photo instead of searching an app.
- Meeting notes need no cloud transcription service.

**Repo:** https://github.com/mewtronic/lens_assist
**Loom:** <link>

## Self-rating

These are honest ratings for what is built and measured. Nothing had been tested on the iPhone when this was written, and the judging is on the live iPhone run. Move a rating up or down after the demo using the note in the last column.

| Area | Weight | Rating | Evidence | After the live run |
|---|---|---|---|---|
| Job-to-be-done completion | ×5 | **L3** | All three briefs are built end to end in one native iPhone app: a voice assistant (online and offline), a food log from one photo, and offline meeting notes with video and audio kept apart. Voice commands open the meeting recorder or the food camera after a yes. | **L4** if a voice turn, a food photo and an airplane-mode meeting all work live on the iPhone 16. **L2** if the app crashes. |
| Skills & context-graph grounding | ×4 | **L4** | <ul><li>Memory: each fact keeps the turn it came from, concepts are indexed across English, Hindi and Hinglish, and a question about the user gets "I don't know" unless a note supports it.</li><li>Food: nutrition comes from INDB rows, never the model.</li><li>Meetings: action owners and due dates are kept only if they were said, and dropped ideas are not reported as decisions.</li><li>Grounding checks replace any unsupported memory answer with the stored note.</li></ul> | Keep |
| Verification, evals & post-deploy loop | ×4 | **L4** | <ul><li>173 automated evals pass, 173/173: routing, privacy, memory, injection, language, meeting notes, voice actions (`evals/results.json`).</li><li>Hindi/English/Hinglish QLoRA before/after on 195 held-out prompts, scored by rules and a blind judge from a different model family: right language 81% → 100%, judge 155–40 (`evals/qlora_bilingual.json`).</li><li>Food: dish recognition over all 3,096 dishes on 1,574 Indian and 25,250 Food-101 test photos, plus an augmentation ablation and camera-degradation tests (`evals/dish_matcher.json`, `evals/food_classifier.json`).</li><li>Every cloud call is logged to CloudWatch, and the in-app ledger shows the exact payload, cost, time to first audio and tokens/s.</li><li>User corrections feed back (the learned katori size).</li></ul> | **L3** if on-phone timings can't be shown in the demo |
| Actions, guard models & HITL | ×4 | **L4** | <ul><li>Privacy firewall on the phone and on the server: a PIN, OTP or password never leaves the phone, and the server refuses with 422 if one gets through.</li><li>Text the camera reads is never followed as an instruction (injection guard).</li><li>A ₹1 budget guard limits cloud spend.</li><li>Voice actions ask before acting.</li><li>The food log asks at most one question and takes one-tap or voice corrections.</li><li>Meeting speakers can be renamed.</li><li>A memory guard falls back to a smaller model instead of crashing.</li></ul> | Keep |
| Latency, unit economics & impact | ×3 | **L3** | <ul><li>On the phone first, so local turns cost ₹0.</li><li>Measured cloud turns cost ₹0.006–0.04, so a 15-turn chat stays well under ₹1.</li><li>A cloud food photo costs about ₹1 with the INDB list cached, or ₹0 on the phone.</li><li>Speech starts clause by clause, and a filler line covers cloud waits.</li><li>4-bit MLX models use MLX's fused GPU operations (kernels).</li></ul> | **L4** if the Log screen shows first-audio times of about 1–2 s on the phone |

Weighted score as drafted: 3×5 + 4×4 + 4×4 + 4×4 + 3×3 = **72 of 100**. With all three live demos working, 4×5 + 4×4 + 4×4 + 4×4 + 4×3 = **80 of 100**.
