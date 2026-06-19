# RPA Min — metric definition (with dial-quality adjustment)

Spec for re-implementing **RPA Min** in another system (e.g. the `pydsb` pipeline feeding Looker)
so it matches the Slack reporter exactly. Language-agnostic; Python + SQL + LookML below.

---

## 1. What RPA Min measures
**RPA Min** (Revenue-Producing-Activity minutes) = total productive phone-floor minutes for an
agent on a given day. It sums four components, all expressed in **minutes**:

| Component | Meaning | Source field (actor output) |
|---|---|---|
| ICD queue minutes | Time waiting for / on inbound queue calls (ICD) | `icd_queue_time_minutes` |
| CRM talk minutes | Live talk time on CRM calls (**excludes voicemail**) | `crm_talk_minutes` |
| Dialpad talk minutes | Live talk time on Dialpad calls | `dialpad_talk_minutes` |
| **Credited dials** | CRM dials, each worth 1 minute, **after the dial-quality adjustment** | derived from `crm_total_dials` + `crm_talk_minutes` |

Each dial is worth **1 minute** (a real dial — pull lead, dial, ring, leave voicemail — takes ~45–60s).

---

## 2. The dial-quality adjustment (the new part)
Anti-gaming guard: rapid ring-and-hangup dialing inflates dial count without producing talk.
The fix credits dials beyond a daily grace **in proportion to CRM talk time**.

**Parameters** (tunable; current production values):
- `GRACE_DIALS = 50`  — first 50 dials/day always count in full
- `MIN_TALK_PER_DIAL = 0.33` minutes (~20 seconds of CRM talk per dial benchmark)

**Rule** (per agent, per day):
```
if crm_total_dials <= GRACE_DIALS:
    credited_dials = crm_total_dials
else:
    talk_per_dial  = crm_talk_minutes / crm_total_dials      # minutes
    factor         = min(1.0, talk_per_dial / MIN_TALK_PER_DIAL)   # 0..1
    excess         = crm_total_dials - GRACE_DIALS
    credited_dials = GRACE_DIALS + excess * factor
```
Notes:
- Only the **dial** component is ever reduced. ICD queue, CRM talk, and Dialpad talk are untouched.
- `factor` is the talk-backed credit rate for dials beyond the grace: ≥20s/dial → 1.0 (full),
  10s/dial → 0.5, 0 talk → 0.0.
- `deducted = excess * (1 - factor)` is the amount removed (useful for transparency/reporting).

**Final metric:**
```
rpa_minutes = icd_queue_time_minutes
            + credited_dials
            + crm_talk_minutes
            + dialpad_talk_minutes
```
(The *unadjusted* legacy value is the same with `credited_dials` replaced by raw `crm_total_dials`.)

---

## 3. Python reference
```python
GRACE_DIALS = 50
MIN_TALK_PER_DIAL = 0.33  # minutes of CRM talk per dial (~20 sec)

def credited_dials(crm_total_dials: float, crm_talk_minutes: float) -> float:
    if crm_total_dials <= GRACE_DIALS:
        return crm_total_dials
    talk_per_dial = crm_talk_minutes / crm_total_dials if crm_total_dials else 0.0
    factor = min(1.0, talk_per_dial / MIN_TALK_PER_DIAL)
    excess = crm_total_dials - GRACE_DIALS
    return GRACE_DIALS + excess * factor

def rpa_minutes(icd_queue_time_minutes, crm_total_dials, crm_talk_minutes, dialpad_talk_minutes):
    return (
        icd_queue_time_minutes
        + credited_dials(crm_total_dials, crm_talk_minutes)
        + crm_talk_minutes
        + dialpad_talk_minutes
    )

# optional transparency fields
def dial_deduction(crm_total_dials, crm_talk_minutes):
    return crm_total_dials - credited_dials(crm_total_dials, crm_talk_minutes)
```

---

## 4. SQL (BigQuery flavor — adjust SAFE_DIVIDE/LEAST for your warehouse)
```sql
WITH params AS (SELECT 50 AS grace, 0.33 AS min_tpd)
SELECT
  agent_name,
  scrape_date,
  CASE
    WHEN crm_total_dials <= p.grace THEN crm_total_dials
    ELSE p.grace + (crm_total_dials - p.grace)
              * LEAST(1.0, SAFE_DIVIDE(crm_talk_minutes, crm_total_dials) / p.min_tpd)
  END AS credited_dials,
  icd_queue_time_minutes
    + crm_talk_minutes
    + dialpad_talk_minutes
    + CASE
        WHEN crm_total_dials <= p.grace THEN crm_total_dials
        ELSE p.grace + (crm_total_dials - p.grace)
                  * LEAST(1.0, SAFE_DIVIDE(crm_talk_minutes, crm_total_dials) / p.min_tpd)
      END AS rpa_minutes_adjusted
FROM raw_rpa CROSS JOIN params p;
```

## 5. LookML (measure on a view that already has the four components)
```lookml
parameter: rpa_grace_dials      { type: number  default_value: "50" }
parameter: rpa_min_talk_per_dial{ type: number  default_value: "0.33" }

dimension: credited_dials {
  type: number
  sql:
    CASE
      WHEN ${crm_total_dials} <= 50 THEN ${crm_total_dials}
      ELSE 50 + (${crm_total_dials} - 50)
            * LEAST(1.0, ${crm_talk_minutes} / NULLIF(${crm_total_dials},0) / 0.33)
    END ;;
}
dimension: rpa_minutes_adjusted {
  type: number
  sql: ${icd_queue_time_minutes} + ${crm_talk_minutes} + ${dialpad_talk_minutes} + ${credited_dials} ;;
}
measure: total_rpa_minutes_adjusted { type: sum  sql: ${rpa_minutes_adjusted} ;; }
```

---

## 6. Worked examples

All five use **100 dials** to isolate the effect of talk time
(100 dials = 50 grace + 50 "excess" dials that must be talk-backed).

**A — Strong talker.** 33 min total talk → talk/dial = 33/100 = 0.33 (exactly the benchmark)
→ factor = 1.0 → credited = 50 + (50 × 1.0) = **100** (full credit).

**B — Decent talker.** 16.5 min talk → talk/dial = 0.165 (half the benchmark)
→ factor = 0.5 → credited = 50 + (50 × 0.5) = **75**.

**C — One good call, mostly voicemails.** 5 min talk → talk/dial = 0.05
→ factor = 0.05 / 0.33 = 0.15 → credited = 50 + (50 × 0.15) = **≈57.6**.

**D — Rapid-fire, zero conversations.** 0 talk → factor = 0.0
→ credited = **50** (only the grace; the other 50 dials earn nothing).

**E — Under the grace.** 40 dials, 5 min talk → 40 ≤ 50 → **40**, no adjustment applied at all.

**The pattern:** one 5-minute call across 100 dials earns almost nothing beyond the grace
(Scenario C). That same 5 minutes spread over only ~15 dials would clear the benchmark and count
fully. The formula rewards **quality of engagement relative to volume** — talk time *per dial* —
not raw talk minutes alone.

Real-team snapshot (2026-06-16): Angelo 203 dials / 0 talk → **50** credited (153 dropped);
John 109 / 6 min → **≈60**; everyone ≤50 dials or ≥20s/dial → untouched.

## 7. Edge cases
- `crm_total_dials = 0` → `credited_dials = 0` (no division).
- `crm_total_dials <= GRACE_DIALS` → full credit regardless of talk.
- Very high talk (`talk_per_dial >= MIN_TALK_PER_DIAL`) → `factor = 1.0` (capped), full credit.
- Keep full precision in the warehouse; round only for display (the Slack report rounds to whole minutes; Hours = rpa_minutes / 60, 1 decimal).
- CRM `crm_talk_minutes` does **not** include voicemail time — this is *why* the 50-dial grace exists (protects legit voicemail-heavy / slow-start dialing).

---

## 8. Unit tests (inputs → expected `credited_dials`)
Use these to confirm a re-implementation matches exactly. Parameters: `GRACE_DIALS=50`,
`MIN_TALK_PER_DIAL=0.33`. Compare with a tolerance (`abs_tol=0.01`) since some are non-terminating.

| crm_total_dials | crm_talk_minutes | expected credited_dials | why |
|---|---|---|---|
| 0   | 0    | 0.000   | no dials |
| 30  | 0    | 30.000  | under grace → untouched |
| 40  | 5    | 40.000  | under grace (Scenario E) |
| 50  | 0    | 50.000  | grace boundary |
| 51  | 0    | 50.000  | 1 excess, no talk → dropped |
| 100 | 33   | 100.000 | talk/dial = benchmark → full (Scenario A) |
| 100 | 16.5 | 75.000  | half benchmark (Scenario B) |
| 100 | 5    | 57.576  | factor 0.1515 (Scenario C) |
| 100 | 0    | 50.000  | grace only (Scenario D) |
| 100 | 50   | 100.000 | talk/dial > benchmark → factor capped at 1 |
| 109 | 6    | 59.842  | John |
| 203 | 0    | 50.000  | Angelo |
| 61  | 27   | 61.000  | talk/dial ≥ benchmark → full credit |

Runnable check (pytest / plain asserts):
```python
import math
# from your_module import credited_dials

CASES = [
    (0, 0, 0.0), (30, 0, 30.0), (40, 5, 40.0), (50, 0, 50.0), (51, 0, 50.0),
    (100, 33, 100.0), (100, 16.5, 75.0), (100, 5, 57.576), (100, 0, 50.0),
    (100, 50, 100.0), (109, 6, 59.842), (203, 0, 50.0), (61, 27, 61.0),
]

def test_credited_dials():
    for dials, talk, expected in CASES:
        got = credited_dials(dials, talk)
        assert math.isclose(got, expected, abs_tol=0.01), f"dials={dials} talk={talk}: {got} != {expected}"
```

Full-metric sanity check:
```python
# icd_queue=100, dials=100, crm_talk=33, dialpad=10  ->  credited_dials=100
# rpa_minutes = 100 + 100 + 33 + 10 = 243
assert rpa_minutes(100, 100, 33, 10) == 243
```
