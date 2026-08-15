# RCE Animation Migrator (Studio Plugin)

Recursively publishes `KeyframeSequence` instances from:

```
ReplicatedFirst["Animations To Reupload"]
```

and rewires the matching `Animation.AnimationId` at the same relative path under:

```
ReplicatedStorage.RCE_Engine.Animations
```

Folders are matched by name/path and created automatically in the destination if missing.
Existing `Animation` instances at the destination are overwritten in place (their `AnimationId`
is updated to point at the freshly-published asset).

This is a first-party dev tool: it only ever touches instances inside the place you have open
in Studio, using your own logged-in publish permissions. No cookies, no external HTTP calls.

---

## Quick start walkthrough

Full step-by-step from a fresh Studio install to your first migration run:

1. **Open your place** in Roblox Studio (the one containing both
   `ReplicatedFirst["Animations To Reupload"]` and `ReplicatedStorage.RCE_Engine.Animations`).
2. **Enable the beta feature:** File → Beta Features → search **"CreateAssetAsync"** → toggle it
   on. This is required — without it every publish attempt fails immediately (see Troubleshooting).
3. **Restart Studio completely.** The beta toggle doesn't take effect until Studio relaunches.
4. **Reopen the same place.**
5. **(Optional) Check "Allow HTTP Requests"** — Home tab → Game Settings → Security. This plugin's
   publish calls go through `AssetService:CreateAssetAsync`, a native engine API, not
   `HttpService`, so it isn't a confirmed requirement for this plugin specifically. It's harmless
   to have on regardless, and worth checking if you run other HTTP-based tools in the same place.
6. **Install the plugin:** copy `src/init.server.lua` into your local Plugins folder (Plugins tab
   → Plugins Folder — see "Option A" below for the exact steps), then restart Studio once more so
   it loads.
7. **Open the panel:** Plugins → Animation Migrator. A **Quick Guide** panel opens automatically
   the first time, summarizing these same steps inside the tool itself — click the **"?"** button
   top-right anytime to bring it back.
8. **Scan**, review the list, then **Migrate** to start publishing and rewiring animations.

The rest of this README covers each of these steps (and the Rojo-based install path) in more
detail.

---

## Required one-time setup: enable the CreateAssetAsync beta feature

This plugin publishes animations using `AssetService:CreateAssetAsync`, Roblox's official
Luau API for programmatic asset creation (added November 2024). As of this writing it still
sits behind a Studio beta toggle:

1. In Studio: **File → Beta Features**.
2. Search for **"CreateAssetAsync"** and enable it.
3. Restart Studio.

If you skip this, every publish attempt fails with:
`CreateAssetAsync and CreateAssetVersionAsync are not available yet`

---

## Option A — Fastest: just copy the script (no build tools needed)

1. Open `src/init.server.lua` in this project.
2. Copy its entire contents.
3. In Roblox Studio: **Plugins tab → Plugins Folder** (opens your local plugins directory).
4. Create a new file there named `RCEAnimationMigrator.lua` and paste the code in.
5. Restart Studio (or use **Plugins → Manage Plugins → Reload**).
6. A new **"RCE Animation Migrator"** toolbar section with an **Animation Migrator** button
   appears — click it to open the panel.

## Option B — Build with Rojo (recommended if you'll keep editing this)

### Prerequisites
- Install Rojo: https://rojo.space/docs/v7/getting-started/installation/

### Build a standalone plugin file
```bash
rojo build default.project.json --output RCEAnimationMigrator.rbxm
```
Drop the resulting `.rbxm` into your local Plugins folder (**Plugins tab → Plugins Folder**).

### Or live-sync while developing
```bash
rojo serve default.project.json
```
Install the Rojo plugin from the toolbox and click **Connect** to stream changes live.

---

## Using the panel

1. Open the place that contains both folders.
2. Click **Plugins → Animation Migrator** to open the dockable panel (float it, dock it wherever
   you like).
3. **Upload to:** choose **My Account (User)** (default) or **Group**. Selecting Group reveals a
   Group ID field.
4. Click **Scan** — walks the source folder and lists every `KeyframeSequence` found, with its
   full relative path, in the log. Nothing is published at this step.
5. Review the list, then click **Migrate**. Every animation starts publishing in parallel
   immediately (see "Performance" below). While running:
   - The **stats bar** shows live Success / Retrying now / Remaining / Total retries / Elapsed /
     ETA.
   - The **progress bar** tracks overall completion.
   - The **log** streams color-coded results (green = success, yellow = a failed attempt that's
     retrying) as each upload finishes — order reflects parallel completion, not scan order.
   - **Cancel** stops the run after in-flight uploads finish their current attempt (nothing
     already published is undone; anything still retrying or not yet started is left unfinished).
6. Failed uploads simply keep retrying on their own until they succeed — there's no need to
   intervene. If you press **Cancel** while something is still retrying, a **Resume Unfinished**
   button appears once the run ends — click it to pick up exactly where you left off, without
   rescanning or re-touching anything that already succeeded.
7. Use the **Log: All / Errors only** toggle to filter the log down to just cancelled/interrupted
   items, and **Clear** to reset it.

Everything logged in the panel is also mirrored to the Output window (View → Output), so you have
a permanent transcript even if you close the panel mid-run.

---

## Performance: maximum parallelism + retry-until-success

There's no concurrency setting anymore — **every animation in the batch publishes in parallel,
all at once.** This is the fastest the tool can go: no ramping, no per-item spacing, no cap to
tune.

**Failed uploads simply keep retrying.** There's no retry limit — an item that fails just waits
(capped exponential backoff: 1s, 2s, 4s... up to 30s between attempts) and tries again,
indefinitely, until it succeeds. The log only records each item's *final* outcome (success or
cancelled) — not every individual failed attempt — so a stubborn item that needed several retries
doesn't flood the log; its success line simply notes how many attempts it took, e.g.
`OK Guns/Glock/Reload (... ) (4 attempts)`. Live retry activity is visible in the **stats bar**
instead: **"Retrying now"** shows how many items are currently past their first failed attempt,
and **"Total retries"** is a running count across the whole batch.

The only way an item ends up incomplete is if you press **Cancel** while it's still retrying —
in that case it's collected into **Resume Unfinished**, which appears after the run ends and lets
you pick up exactly where you left off without re-touching anything that already succeeded.

**Honest expectation-setting:** the real ceiling on throughput is Roblox's server-side rate limit
for asset creation, which isn't publicly documented and can vary — firing everything at once may
mean a large batch sees a wave of retries in the first few seconds before things settle, rather
than a smooth ramp. It should still finish faster overall for most batch sizes since there's no
artificial pacing at all, but for very large batches (hundreds of animations) that wave of retries
is expected behavior, not a bug — watch "Retrying now" in the stats bar rather than assuming
something's wrong.

---

## Troubleshooting

**`CreateAssetAsync and CreateAssetVersionAsync are not available yet`**
The beta feature isn't enabled (or Studio wasn't restarted after enabling it). See setup section
above.

**`PermissionDenied` (or similar `Enum.CreateAssetResult` failure)**
The logged-in Studio account doesn't have permission to publish assets for this place/group.
Confirm you can publish an animation manually via Studio's built-in Animation Editor (Avatar tab
→ Animation Editor → open a KeyframeSequence → Publish) to rule out account-level issues first.
If using Group upload, confirm your account has asset-creation permissions in that group.

**A burst of failures partway through a large batch**
Expected and handled automatically — those items just keep retrying with backoff (watch "Retrying
now" and "Total retries" in the stats bar) until they succeed. There's no need to intervene. If
items seem permanently stuck retrying for a very long time without ever succeeding, that's more
likely an account/place permission issue than a transient rate limit — switch the log to **Errors
only** and check the specific `Enum.CreateAssetResult` value being reported each attempt.

**I pressed Cancel and now some animations are missing / not migrated**
Expected — Cancel stops in-flight retries rather than letting them finish. Anything that hadn't
succeeded yet is collected into **Resume Unfinished**, which appears once the run ends. Click it
to pick up exactly where you left off.

**Some animations take a long time / seem stuck**
Normal for a large batch under load — they're retrying automatically with backoff, not stuck.
Check "Retrying now" and "Total retries" in the stats bar. Destination `Animation.AnimationId`
values are only ever updated on actual success, so nothing is left in a half-migrated state.

**The panel doesn't show up / toolbar button does nothing**
Check Output for `[RCE Migrator] Plugin loaded. Open the panel from the Plugins toolbar.` on
Studio startup. If you don't see it, the file likely isn't in the right Plugins folder location,
or Studio needs a restart after adding it.

---

## File structure

```
RCEAnimationMigrator/
├── default.project.json   # Rojo project manifest
├── src/
│   └── init.server.lua    # entire plugin -- GUI + migration logic
└── README.md               # this file
```
