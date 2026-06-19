# RPA Min - Daily / Week-to-Date Slack Reporter

Double-click a `.bat` file and this:

1. Tells your Apify actor **`eyecrackcodes/dsb-rpa-scraper`** to scrape **today** (or **this week so far**).
2. The actor logs into **Dialpad, ICD, and CRM** and returns each agent's numbers.
3. This script adds them up into **RPA Min** and posts a ranked leaderboard to **Slack**.

> **RPA Min** (per agent) = ICD queue minutes + CRM total dials + CRM talk minutes + Dialpad talk minutes.
> Each dial counts as **1 minute** on purpose. The actor already calculates this as `rpa_minutes`; this script just sums it across the dates you ask for and makes it pretty.

---

## Files in this folder

| File | What it is |
|---|---|
| `RPA-Today.bat` | **Double-click** -> report for today |
| `RPA-Week-To-Date.bat` | **Double-click** -> report for Monday through today |
| `rpa-report.ps1` | The actual engine (you don't run this directly) |
| `config.json` | Your two secrets live here (Apify token + Slack URL) |
| `README.md` | This file |

---

## One-time setup (about 5 minutes)

### Step 1 - Create a Slack Incoming Webhook
This is the "mailbox address" the script drops the message into. It is tied to **one channel**.

1. Go to **https://api.slack.com/apps** and click **Create New App** -> **From scratch**.
2. Name it (e.g. `RPA Reporter`) and pick your workspace.
3. In the left menu click **Incoming Webhooks** -> toggle **On**.
4. Click **Add New Webhook to Workspace**, choose the channel (e.g. `#rpa-daily`), click **Allow**.
5. Copy the **Webhook URL**. It looks like `https://hooks.slack.com/services/T000/B000/XXXX`.

### Step 2 - Paste your secrets into `config.json`
Open `config.json` in Notepad and fill in the two values:

```json
{
  "apifyToken": "apify_api_...your token...",
  "slackWebhookUrl": "https://hooks.slack.com/services/T000/B000/XXXX",
  "weekStartsOn": "Monday",
  "timezone": "Central Standard Time"
}
```

- `apifyToken` is pre-filled with your existing token. **See the security note below - you should rotate it.**
- `slackWebhookUrl` is the URL you copied in Step 1.

### Step 3 - Run it
Double-click **`RPA-Today.bat`**. A black window opens, shows progress for a few minutes, then your Slack channel gets the report. Done.

---

## How it works (so you can change it later)

1. **Dates.** "Today" = today in Central time. "Week-to-date" = Monday -> today.
2. **Credentials.** Your Dialpad key and ICD/CRM password are **never stored in these files**. The script grabs the *encrypted* input from your most recent Apify run and reuses it, only swapping the dates. So the only secret you manage here is the Apify token.
3. **Run + wait.** It starts the actor and polls every 10 seconds until it finishes (~4 min per day).
4. **Math.** It reads the results and sums each agent's `rpa_minutes` across the date range, plus the four components.
5. **Slack.** It builds a [Block Kit](https://docs.slack.dev/block-kit/) message: a header, team total, top-3 medals, and an aligned leaderboard table, then posts it to your webhook.

---

## Why week-to-date is slow

The actor scrapes **one day at a time** (it drives a real browser for ICD and CRM). So a 5-day week takes roughly **5 x 4 = 20 minutes**. The window will sit there polling - that's normal. (If you want this faster later, the actor itself would need to be changed to use the apps' native date-range filters in a single pass.)

---

## Security note (please read)

The Apify tokens were shared in a chat, so treat them as exposed:

1. In Apify: **Settings -> Integrations -> API tokens**, delete the old token and create a new one.
2. Paste the new token into `config.json`.
3. Keep this folder off shared drives / git - `config.json` holds live secrets.

---

## Troubleshooting

| Symptom | Fix |
|---|---|
| "slackWebhookUrl is missing" | You didn't paste the webhook into `config.json`. |
| "Could not find a previous run" | Run the actor once in the Apify console first so there's an input to reuse. |
| Window flashes and closes | Right-click the `.bat` -> Edit to confirm it's intact, or run it from an open PowerShell window to see the error. |
| Run status `FAILED` | Open the link printed in the window to see the Apify run log (usually a Dialpad/ICD/CRM login issue). |
| Numbers look like all zeros early in the day | Expected - agents haven't made calls yet. |

---

## Desktop shortcuts

Two shortcuts were placed on your desktop so you don't have to open this folder:

- **RPA - Today**
- **RPA - Week To Date**

Double-click either one. (They just point back to the `.bat` files here.)

---

## Automatic schedule (already set up)

A Windows Task Scheduler job named **`RPA Min - Daily`** runs the *today* report automatically, **Monday-Friday only**, at:

> 9:00 AM, 11:00 AM, 12:30 PM, 2:00 PM, 3:00 PM, 4:00 PM, 5:15 PM, 6:15 PM

It runs hidden (no popup window) and posts to whatever `slackWebhookUrl` is set to in `config.json`. It only runs while you're logged into Windows.

**Manage it** (open PowerShell and paste):

```powershell
# See it / next run time
Get-ScheduledTaskInfo -TaskName 'RPA Min - Daily'

# Pause it (stop auto-posting)
Disable-ScheduledTask -TaskName 'RPA Min - Daily'

# Resume it
Enable-ScheduledTask -TaskName 'RPA Min - Daily'

# Run it right now
Start-ScheduledTask -TaskName 'RPA Min - Daily'

# Remove it entirely
Unregister-ScheduledTask -TaskName 'RPA Min - Daily' -Confirm:$false
```

You can also find it in the **Task Scheduler** app (search the Start menu) under the main library.

---

## Going live (test channel -> production)

Right now everything posts to your **test** channel. When the numbers look right and you're ready for the real **ll-remote-chatter** channel:

1. Open `config.json`.
2. Copy the URL from `_slackWebhookUrl_PROD` into `slackWebhookUrl` (replace the test URL).
3. Save. That's it - both your manual clicks and the automatic schedule now post to production.

(To switch back to testing, copy `_slackWebhookUrl_TEST` back into `slackWebhookUrl`.)
