# Slack announcement — RPA Min dial-credit update

## Recommended (full version)

📣 **Update: how RPA Min counts your dials**

Quick context — **RPA Min** measures real phone-floor productivity: your ICD queue time, CRM dials, CRM talk time, and Dialpad talk time. We count each dial as **1 minute** because a real dial — pulling the lead, dialing, waiting on the ring, leaving a voicemail — takes about 45–60 seconds.

**What's changing:** we're adding a light quality check so dial credit reflects *real* dialing — without punishing a normal day's work.

• **Your first 50 dials each day always count in full.** No strings attached.
• **Beyond 50**, dials are credited in proportion to your talk time — benchmark is roughly **20 seconds of CRM talk per dial**. At/above that, every dial still counts fully; below it, the extra dials count proportionally (≈10 sec/dial ≈ half, 0 talk ≈ none).
• Your **talk time and queue time are never touched** — only un-backed dials beyond the first 50.

**What it looks like** — say you made **100 dials** in a day:
• Lots of real conversations → **all 100** count.
• About half as much talk → **~75** count.
• One quick call, the rest voicemails / no-answers → **~58** count.
• Pure ring-and-hangup, no conversations → **50** count (just your free first 50).
• Made **fewer than 50** dials total? **Everything counts — always.**

(Rule of thumb: past your first 50, aim for about **20 seconds of talk per dial** — basically, be in real conversations, not just spraying dials.)

**Why:** so the board rewards the people actually having conversations. Rapid-fire ring-and-hangups used to pad the number into the hundreds without moving a single deal. That stops now. If you're working your leads the right way, **you won't feel a thing — and your standing only gets stronger** next to anyone who was padding.

**The simple version:** dial with intent. Your first 50 are free; past that, real conversations carry the weight. The board is now an honest reflection of the work you put in.

Questions? Drop them here — I'm happy to walk anyone through their own numbers one-on-one.

---

## TL;DR (pin / short version)

🔧 **RPA update:** your **first 50 CRM dials/day always count**. Beyond 50, dials count **in proportion to your talk time** (benchmark ≈20 sec of talk per dial). Talk + queue time are never reduced. Dial with intent — real conversations win.

---

## Rollout order
1. Post the announcement above to the channel.
2. Tell me ("turn it on") or set `dialQualityCheck.enabled` to `true` in config.json — the rule activates on the next report.
3. The first adjusted report includes a transparent footer naming any agent whose dials were discounted (with their talk/dial), so it's never a mystery.

## Settings (config.json -> dialQualityCheck)
- `minTalkPerDial`: 0.33  (= ~20 sec of CRM talk per dial benchmark)
- `graceDials`: 50  (first 50 dials always count in full)
- `enabled`: false  (currently OFF — flip to true after announcing)
