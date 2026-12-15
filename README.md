# Limits

Choose **ChatGPT**, **Antigravity** or **Both** in the macOS menu bar panel. Limits remembers your choice and only refreshes the providers you select. Open **Forecast** to check your balance and compare estimated API costs with token use.

<img src="docs/screenshots/menu-light.png" width="360" alt="Light menu with example limits"> <img src="docs/screenshots/menu-dark.png" width="360" alt="Dark menu with example limits">

## Appearance

Choose the sun for **Light**, the half-filled circle for **Follow macOS**, or the moon for **Dark**. The app follows macOS by default. A change in the menu or forecast applies to both and stays in effect after you quit.

## Exploring the forecast

- Drag the glass sphere to turn the rings. Liquid height shows the remaining percentage. The small satellites are decorative.
- Move across the graph to inspect a reading or an estimate. The sphere follows the cursor. Press play under it to run through the visible timeline in 12 seconds.
- **Try a pace** adjusts a scenario. The sphere shows the amount left at reset.
- Press pause to stop ambient motion. The app honours Reduce Motion and stops continuous drawing while the window is hidden.
- Click **3D** or press ⌘D in the window to compare the classic chart. Press ⌘Q to quit Limits.

The Metal renderer computes the glass, liquid, lights and orbital paths on the GPU. If Metal is unavailable, a simple circular gauge shows the percentage.

## Reading the panel

- Each plan sphere shows the share remaining. The clock shows time until reset. Hover over a sphere for the exact reset date and time.
- The solid line tracks weekly allowance left. The dashed line shows an even pace. A new account starts with a dot. The line grows as the app records readings.
- Expand **Models** for the other Antigravity limits and the models in each group. GPT models listed by Google use Antigravity limits. The separate ChatGPT section uses the signed-in Codex account.
- Open **Forecast** under Antigravity (⌘U) or ChatGPT (⌘2). **API estimate today** (⌘D) opens the same window with costs selected.
- Press ⌘R to refresh. The app also refreshes every two minutes and on wake. A failed refresh marks the saved reading and clears that provider's menu bar percentage. Expired windows show a dash until the provider confirms the next limit.
- Use the ellipsis for account details, Google sign-in, launch at login, menu bar placement and quit.

## Accounts

**Antigravity** uses the existing Google sign-in and quota summary. For first-time sign-in, launch with `ANTIGRAVITY_OAUTH_CLIENT_ID` and `ANTIGRAVITY_OAUTH_CLIENT_SECRET` configured. Choose **Sign in with Google**. The browser redirects to a temporary local listener.

**ChatGPT** uses [Codex app-server](https://learn.chatgpt.com/docs/app-server) and its current sign-in. Sign in with ChatGPT in Codex. Limits looks for the Codex CLI bundled with ChatGPT first, then checks Homebrew, /usr/local/bin, Codex.app and ~/.local/bin. It requests account metadata and rate limits. The local activity scanner reads model names, token counters and rate-limit readings from the last 30 days of Codex session files, including archived sessions. It keeps these counters in memory. Live readings take priority over log readings from the same minute. The app never reads Codex credentials or browser cookies.

The ChatGPT panel shows the windows your account reports. [OpenAI explains which features share an allowance](https://help.openai.com/en/articles/20001625-understanding-chatgpt-and-codex-usage-limits). Instant chat is excluded. This panel does not count ordinary messages.

## ChatGPT credits

When your included allowance runs out, the menu bar shows your remaining credits. **Forecast** opens the credit graph. Click **Plan limits** to check when your allowance resets, then click the credit balance to return.

Codex reports a balance. Limits estimates net use by subtracting that balance from the first reading it has for the current week. For example, a drop from 1,000 to 740 shows 260 net credits used. A top-up reduces that figure. Other products can draw on the [same credit balance](https://help.openai.com/en/articles/12642688-using-credits-for-flexible-usage-in-chatgpt-personal-plans). Adding credits to the API estimate would count some activity twice.

The dashed line projects the last two hours of use, including quiet minutes. It needs at least 30 minutes of readings and three decreases while the allowance is exhausted. The projection stops at zero or the plan reset, whichever comes first. A sustained increase or a gap over 30 minutes starts a new sample.

Limits matches local credit readings by account, plan and weekly reset. If Codex omits the balance or the session lacks an account ID, Limits skips that reading. It keeps the API estimate available separately.

## Forecast and activity

Click **Forecast** under either provider. Switch with ⌘1 for Antigravity or ⌘2 for ChatGPT. If the account has both limits, click **Weekly limit** to switch to the five-hour view.

- The solid line shows readings. Dashes show what may happen if your pace continues. Hover for the time and percentage. Orange marks a possible run-out before reset.
- **Even pace** is the percentage of the full allowance you can use each day or hour until reset. **Try a pace** previews a different rate. **Reset** clears your scenario without changing your account.
- Hover over a bar to see usage by model. **Type** splits tokens into input, cached and output. Select a day to see hours. Codex also has a two-hour view in five-minute intervals. Longer ranges appear as history builds.
- Both providers open in **Cost**. Switch to **Tokens** in the same chart. The dashed line on the bars marks the average per completed interval. Quiet periods count. The current interval, future intervals and periods missing prices are excluded from the cost average.
- The magnifier switches between the full week and a closer view near reset or a possible early run-out. Hover over the forecast to see the estimated percentage left and its range at that time.
- Press Esc to leave a scenario or day, then to close the window. ⌘R refreshes the selected accounts.

The percentage comes from the provider. Local token counts show activity on this Mac. They cannot tell you exactly how much of the account limit each model consumed. Activity may include multiple sign-ins on the same Mac and excludes work done elsewhere.

### Reading the range

An early estimate can appear after 15 minutes. With six or more measured intervals of at least five minutes and three increases, **80% pace range** shows how the forecast varies across 1,000 resamples of those intervals. It assumes continued use. A short burst of work may suggest a much earlier run-out than a typical week.

Once the weekly forecast has at least three days of history covering 14 hours each, six hours in the current cycle and three increases, **80% range** shows the middle 80% of 2,000 simulated usage paths at each time. The model samples daily usage and accounts for busier hours. The range describes the simulations. It does not guarantee a particular outcome. The chart hides the band when there is too little variation or data. Manual pace scenarios draw a single line.

### Cost estimates

**Cost** estimates the API value of local activity in rand. Your subscription bill is separate. Hover over the total for the USD equivalent and exchange rate. A ≥ symbol marks totals missing some prices. The model breakdown splits the priced amount.

Codex estimates use [OpenAI Standard text rates](https://developers.openai.com/api/docs/pricing) checked on 12 December 2026. The app counts uncached input, cached input and output separately. It applies long-context rates per request when input exceeds 272,000 tokens, including cached input. See [GPT-6.3 Astra](https://developers.openai.com/api/docs/models/gpt-6.3-astra) and [GPT-5.6 Terra](https://developers.openai.com/api/docs/models/gpt-5.6-terra). Separate cache writes, tools, media and speed tiers are outside this estimate. Add or override a model prefix in `pricing.json` to change local prices. The app keeps your configured USD to ZAR conversion.

Antigravity estimates cover up to 90 days. When a database is replaced, the scanner starts from the new file’s current position to avoid counting old rows twice. Some activity around that change can be missing.

## Storage

Limits keeps the original bundle ID and `~/Library/Application Support/AntigravityLimits/` folder to preserve settings, sign-in and usage history.

| File | Contents |
|---|---|
| `oauth_creds.json` | Google sign-in and project information, mode 0600 |
| `quota_history.json` | Gemini weekly and five-hour readings |
| `codex_history.json` | Separate ChatGPT weekly and five-hour readings, where available |
| `codex_credits.json` | Current weekly credit readings grouped by hashed account ID |
| `pricing.json` | Editable rates per million tokens and the USD to ZAR exchange rate |
| `usage_cache.json` | Antigravity half-hour token totals and last scanned database rows |

Quota history is kept for 90 days. The local scanner opens Antigravity conversation databases read-only and extracts usage metadata. It skips unchanged files and reads only new rows in changed files.

## Build and test

Requires Apple silicon, macOS 14 or later and Swift 6. No external Swift packages.

```sh
rtk proxy ./script/build_and_run.sh --verify
rtk proxy env CHECK_LIVE_LIMITS=1 swift test
```

The first command tests, builds and runs a signed local copy in `dist/`. The second checks both signed-in accounts. Ordinary `swift test` skips the live check.

Quit Limits and any older copies of AntigravityLimits or Usage Depth before installing. Running two copies can overwrite history.

```sh
rtk proxy ./build.sh
rtk proxy open "/Applications/Limits.app"
```

The installer uses an available Apple Development identity or signs locally with an ad hoc signature. Pass an alternate destination ending in .app to `build.sh` to stage a copy.

Use `--forecast` to open the ChatGPT view. Use `--render-preview <folder>` on the executable for sample panels and charts based on your local cache. Add `--live` to render current readings. Add `--tour` with `--live` for a 24 fps PNG sequence of the chart and sphere. Keep personal previews private.

## License

[MIT](LICENSE). The ChatGPT icon comes from [CodexBar](https://github.com/steipete/CodexBar) under its [MIT license](CodexBar-LICENSE.txt).
