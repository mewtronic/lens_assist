# Submission draft (Lenskart Vision Hack, AI + Hardware, AI Engineer)

**Project name:** Buddy: one assistant for your glasses, online or offline

**Who it's for:** People who wear Lenskart glasses and want help through the day without handing their private life to the cloud. That means quick questions in Hindi, English or Hinglish, logging meals with a look, and walking out of a meeting with the notes already written.

**What it is:** A native iPhone app with three jobs on one set of on-phone models.
- **Voice assistant:** speech-to-text (Apple's on-device recogniser, or WhisperKit) and a language model (Gemma 4 E2B, MLX, which also does vision) run on the iPhone. It understands Hindi, English and Hinglish and answers in English by default. A router sends only live-information or hard-reasoning turns to Claude on AWS Bedrock. Every cloud call is logged with its cost.
- **Food log from one photo:** an on-phone vision model (Gemma 4 E2B), or Claude Sonnet 5.5 when the user chooses and is online, finds each item and estimates grams with a range. Nutrition comes from the INDB table. The app asks at most one question, takes one-tap or voice corrections, learns the size of your katori, and shows day totals, weekly trends and specific insights.
- **Meeting notes, fully offline:** live words on screen, video and audio recorded as separate files, who-said-what (SpeakerKit on the audio), summary, decisions and action items with owners and dates. All of it is checked against the transcript, in airplane mode.

**Why it beats what people do today:**
- Assistants either work only online, or work offline but forget everything and guess. Buddy answers on the phone first, keeps context across online/offline switches, and says "I don't know" for things it was never told.
- A PIN or OTP never leaves the phone: it is redacted on the phone, and the server refuses (HTTP 422) if one ever gets through.
- A 15-turn chat costs a few paise, not rupees, against a ₹1 budget the app enforces.
- Food logging becomes one photo instead of searching an app.
- Meeting notes need no cloud transcription service.

**Repo:** https://github.com/<user>/lens_assist
**Loom:** <link>

## Self-rating (fill in after the live run)

| Area | Weight | Rating | Evidence |
|---|---|---|---|
| Job-to-be-done completion | ×5 | L? | Three briefs end to end on an iPhone 16; demo script in README |
| Skills & context-graph grounding | ×4 | L? | Memory with provenance (source turn), concept index across en/hi/Hinglish, INDB-grounded nutrition, grounding checks on memory answers and meeting actions |
| Verification, evals & post-deploy loop | ×4 | L? | 173-case eval suite (173/173, `evals/results.json`, incl. 10 meeting-notes and 28 voice-action checks); Hinglish QLoRA before/after test (`evals/qlora_hinglish.json`), per-call CloudWatch log line, in-app ledger with exact payloads, TTFA p50/p90, tok/s |
| Actions, guard models & HITL | ×4 | L? | Privacy firewall on phone and server (fail-closed), camera-text injection guard, budget guard, one-question rule, one-tap and voice corrections, speaker rename |
| Latency, unit economics & impact | ×3 | L? | On-phone first; clause-by-clause speech; filler line covers cloud wait; about ₹0.006–0.04 per cloud chat turn; food about ₹1 per photo in the cloud, ₹0 on the phone |
