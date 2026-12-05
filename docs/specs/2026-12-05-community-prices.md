# Community prices: shared price database, price guide and sync client

2026-12-05 · Draft · Written from an interview with the user

## Problem and why

PriceScout only knows the vendors you personally visit. Its prices come from your own `pricescout_history.json`, so thinly traded items often show "1 vendor only" or a price based on a few shops. Every PriceScout player records the same kind of data, but nobody's data is shared.

This feature combines everyone's recorded vendor prices in one database on Cloudflare Workers and D1. The combined prices come back to the mod in game, and anyone can see them on a public price guide at fo76.orboro.net. For now, a desktop client moves the data between the game's `Data\modsdata` folder and the API, because the mod itself has no network access. If xScal ever offers mods an HTTP API (it doesn't today; see [xScal network access](https://github.com/DCHoaxer/xScal#network-access)), the mod should be able to talk to the same API directly and the client becomes optional.

A good result: a player who installs the client sees prices in game, in the Better Containers feed and in market-price mode built from many players' observations. Anyone can look up an item's price on the web without installing anything.

## Goals

- A player who installs the client and agrees to share has their new observations uploaded within a few minutes of closing the game, without doing anything.
- A player who installs the client (sharing or download only) gets a community price in game, at their next login, for any item that 2 or more contributors have reported, including items they have never seen at a vendor themselves.
- The in-game panel, the Better Containers feed and market-price mode use one merged price (own and community observations; for sharing players each shop is counted once, see D26), still worked out with the player's own `sellMethod`, percentile, item value weight and `roundTo` settings.
- Anyone can search fo76.orboro.net/prices for an item and see its sell, market and typical price, the price range, vendor count and a price-over-time chart, with no login.
- One install key cannot set an item's community price alone, and the admin can revoke a key and remove everything it uploaded with one script.
- The upload API is simple enough that the mod could call it directly if xScal adds HTTP for mods: one JSON POST with the key in a header.

**Non-goals**

- User accounts, sign-up or login, on the site or in the client.
- An admin web page. Moderation is npm scripts against D1 for v1.
- Letting site visitors pick a sell method. The guide shows the mod's default figures only.
- Matching items across languages (by form ID or otherwise). Each language is its own market.
- Reputation weighting of contributors. It may come later; v1 uses the two-contributor rule.
- Writing into `pricescout_history.json`. The player's own history is never changed by the client.
- Bundling the client in the mod's Nexus zip.

**Anti-goals**

- Exposing who runs which shop. Vendor hashes are 32-bit hashes of player names and easy to reverse with a name list, so they never leave the server: not on the site, not in any API response, not in the community file.
- Corrupting or losing a player's local data, or writing to `Data\modsdata` while the game is running.
- One person being able to move the price of an item that others rely on.
- Uploading anything without the player having agreed to share.

## Users and scenarios

- **Contributors:** PriceScout players who run the client with sharing on.
- **Download-only players:** run the client but chose not to share. They still get community prices.
- **Site visitors:** anyone checking a price, mod or no mod.
- **Admin:** the user, who runs the moderation scripts.

### Upload after a play session (priority 1)

The core loop: the game closes, and the client sends what the mod recorded.

- **Given** sharing is on and the game is running, **when** Fallout76.exe exits, **then** the client reads `pricescout_history.json`, uploads every observation newer than its last successful upload, and records the new upload point.
- **Given** an upload partly failed (network drop, server error), **when** the client retries, **then** it sends the same observations again and the server ignores the ones it already has. Nothing is double-counted.
- **Given** two players visited the same shop on the same day and saw the same price for an item, **when** both upload, **then** the server stores that as one observation of that shop.

### Community prices in game (priority 1)

The reason to install the client.

- **Given** the client has downloaded community data and the game is closed, **when** it writes `pricescout_community.json` and the player logs in, **then** the mod reads it and merges it with the player's own history.
- **Given** a sharing player, **when** the client downloads the community file, **then** it leaves out every shop that player's key reported, because those are already in the player's own history. The mod adds the two together, so each shop is counted once.
- **Given** a download-only player who visited a shop that others also reported, **when** the mod works out a price, **then** that shop may count twice (once from their history, once from the community file). This is accepted (D26).
- **Given** an item the player has never seen but 2+ contributors have, **when** the player highlights it at a vendor, **then** the panel shows a sell price and notes the split, e.g. `sell 50  typical 115  23 vendors (0 yours)`.
- **Given** the community file is missing, invalid JSON or from an older format version, **when** the mod loads, **then** it uses the player's own history only and says why in `pricescout_diag.json`.

### First run and consent (priority 1)

- **Given** a fresh install, **when** the client opens for the first time, **then** it finds the game folder (default `C:\Games\Steam\steamapps\common\Fallout76`, the same default `install.ps1` uses, or the player picks it), explains what sharing sends (item, price, count, time, a hash of the shop owner's name, menu type, game language), and offers **Share and download** or **Download only**.
- **Given** either choice, **when** the player confirms, **then** the client gets an install key from the server, stores it, and runs a first sync.
- **Given** the player changes the sharing choice later in settings, **when** they turn sharing off, **then** no further uploads happen. What was already uploaded stays.

### Price guide lookup (priority 2)

- **Given** a visitor on fo76.orboro.net/prices, **when** they search "healing salve", **then** they see matching items for the selected language (English by default) with sell price and vendor count, and can open an item.
- **Given** an item page, **then** it shows sell (25th percentile, rounded to 5), market (25th percentile, not rounded), typical (median), low to high range, vendor count, last-updated time and a price-over-time chart. Legendary items note that only the first star's effect is part of the key.
- **Given** an item reported by only one contributor, or seen at only one vendor, **then** the guide shows no price for it (it can be listed as "not enough data" or left out).

### Moderation (priority 2)

- **Given** someone is uploading fake prices, **when** the admin runs the report script, **then** it lists keys by upload volume, by the share of their observations outside Tukey's fences (worked out per item and language over all vendors), and grouped by the IP hash that issued them.
- **Given** a bad key, **when** the admin runs the revoke script, **then** the key is rejected from then on, its links to observations are removed, any observation no other key reported is deleted, and affected prices are recalculated on the next run.

### Hub page (priority 3)

- **Given** a visitor at fo76.orboro.net, **then** a small landing page links to the price guide and to the PriceScout mod and client downloads, with room for other Fallout 76 tools later.

## Decisions

| # | Decision | Why | Decided by |
| --- | --- | --- | --- |
| D1 | Anyone running the client can contribute. The server issues an anonymous install key on first run; no sign-up. | Most data with the least friction. Abuse is handled by D5 instead of accounts. | user |
| D2 | Sync is two-way: upload observations, download combined data for the mod. | Players get a benefit in game, which is the reason to install the client. | user |
| D3 | The client uploads raw observations, not per-item summaries. The server removes duplicates across players. | Lets the server count each shop once across players, trim outliers, change the calculation later, and accept the same payload from the mod someday. | user |
| D4 | Community data goes in a separate `pricescout_community.json`: one entry per vendor per item over 30 days (see D29). The mod merges it with the player's history and applies the player's own settings. Requires a mod release. | The player's own history is never touched, and local sell settings still apply. | user |
| D5 | An item gets a community price only once 2+ install keys have reported it (counting only keys that pass D25). Each key is rate-limited, and a key can be revoked along with everything it uploaded (see D28). | One faker can't set a price alone. | user |
| D6 | Each game language is a separate market. Observations are tagged with the language the client reads from the game's settings. The site defaults to English with a language switch. | Item keys are display names, so languages can't be mixed. | user |
| D7 | Hub site at fo76.orboro.net: landing page at `/`, price guide at `/prices`, API under `/api/prices/`. | The user wants room for other Fallout 76 tools later. | user |
| D8 | New repo for the site and API (Worker + D1), with generic names (repo `orboro-fo76`). The desktop client gets its own repo, `price-scout-app`. The mod repo stays a plain AS3 build. | Different toolchains and release cycles. Generic names match the hub. | user |
| D9 | Desktop client uses Astir's stack (Tauri 2 + React), runs in the tray, starts with Windows, syncs after Fallout76.exe exits and refreshes the download every few hours while the game is closed. Never writes files while the game runs. Follows Hidden Lodge's desktop-to-site sync pattern. | Syncs at the right time without the player remembering, and avoids file conflicts with the running game. | user |
| D10 | First run asks: **Share and download** or **Download only**. Changeable in settings. | Upfront consent; download-only players still benefit. | user |
| D11 | Raw observations kept 90 days. A daily cron rolls older ones into one row per item, language and day (low, lower quartile, median, high, vendor count), kept forever. | Bounded D1 size, with long-term charts. | user |
| D12 | Client shipped as a per-user installer on GitHub Releases with Tauri auto-update, and as an optional file on the PriceScout Nexus page. | Players find it on Nexus; updates arrive on their own. | user |
| D13 | Moderation is npm scripts against D1: report suspicious keys, revoke a key, delete its observations. | Nothing to build or secure as a web admin yet. | user |
| D14 | In game, one merged price; the panel notes how many vendors are the player's own, e.g. `23 vendors (5 yours)`. The feed and market-price mode use the merged price. | Same panel and feed behavior as today, with more data. | user |
| D15 | The guide shows the mod's default figures only (sell = 25th percentile rounded to 5, market, typical, range, vendors, chart). | Matches what players see in game; simpler pages. | user |
| D16 | Vendor hashes never leave the server (site, API, community file). See D26 for the community file. | A 32-bit hash of a player name is easy to reverse, and anyone can get a key and download the file. | user |
| D17 | Uploads can be repeated safely: the server ignores an exact repeat (item, vendor, price, day, language). The client keeps the time of its last successful upload and sends only newer entries. | A failed or interrupted sync can just be retried. | agent |
| D18 | Upload is one JSON POST with the install key in a header, in a format the mod could produce itself. | Keeps the standalone (xScal) path open. | agent |
| D19 | Community file target size about 5 MB or less: at most the 50 most recent vendors per item. | xScal's limit is 20 MB, but parsing a large JSON file in the HUD at login could cause a stutter. | agent |
| D20 | The server drops observations stamped more than an hour in the future or older than 60 days. | Clock mistakes and stale data; matches the mod's 60-day pruning. | agent |
| D21 | The server recalculates prices on a cron schedule using the mod's default method: last 30 days, each vendor once per item (its cheapest stack on the latest day seen), free and 40000+ listings left out, single-vendor items get no price. | The guide matches the mod. | agent |
| D27 | No outlier trimming in community prices: the server uses the mod's default (25th percentile) as is. Tukey's fences, per item and language over all vendors, are used only in the admin report to flag keys. | Web and in-game prices agree on the same data. D5 and D23 do the protecting. | user |
| D22 | Legendary items are included, keyed as the mod keys them (`name|level|stars`, name includes the first star's effect). | Same keys as the mod and Better Containers. | agent |
| D23 | Per item and language, the shops a single key reported alone may be at most half of the vendors counted. Extra ones from that key are left out, keeping its most recent. Shops that 2+ keys reported don't count toward any key's cap. | The two-contributor rule alone lets one key flood an item with invented shops once any second key reports it. | agent |
| D24 | Working name for the client: "Price Scout Sync". | Clear on Nexus next to the mod. | agent |
| D25 | Cheap friction against one person running many keys: a per-IP limit on new keys per day (only a hash of the IP is stored, for that check and for admin grouping), and a new key doesn't count toward D5 until it is 3 days old and has uploaded from several separate syncs. | Stops casual abuse. A determined faker can still get around it, and that's accepted. | user |
| D26 | The community file uses opaque vendor IDs that differ in every download, and leaves out every shop the requesting key reported. The mod adds its own history to the community entries without trying to match shops across the two. | Nothing in a download can be reversed into a player name. The cost: a download-only player's own shops can count twice. | user |
| D28 | Every key that reports an observation gets credit (a link table between keys and observations). Revoking a key removes its links and deletes only the observations no other key reported. | A shop confirmed by two players keeps its second contributor, and revoking a faker doesn't delete genuine data. | agent |
| D29 | The server reduces each vendor to one entry per item before writing the file: the cheapest price on the latest day it was seen (the mod's own rule). It applies the D23 cap first, then D19's 50-vendor limit. The mod's name-only fallback for legendaries uses community entries too. | The mod's existing price code works on the entries unchanged, and the file stays small. | agent |
| D30 | The client stores the game language at each sync. If it changed since the last sync, the client skips uploading the entries recorded in that window (their language is unknown) and moves its upload point past them. It writes the community file for the current language only, and downloads it again when the language changes. | The history file has no language field, and a mod format change isn't worth it for a rare case. | agent |

"user" means the user chose it in the interview. "agent" means the interviewer made the call (a default, or a choice the user handed over), so check those first.

## Approaches considered

**Getting community data into the mod.** (a) A separate community file the mod merges (picked). (b) Merging community entries into `pricescout_history.json`: no mod change, but it permanently mixes the player's data with everyone else's, breaks the 200-entries-per-item cap and risks the only copy of their history. (c) Server-computed prices per item: a small file, but the player's own sell method settings would stop applying to community data.

**Who can upload.** Anonymous install keys (picked) vs. accounts like Astir (more friction, fewer contributors) vs. invite-only keys like Hidden Lodge's single shared key (hardest to abuse, but too little data).

**When the client syncs.** A tray app triggered by game exit (picked) vs. launch-sync-close (easy to forget) vs. Hidden Lodge's sync-on-open and every 6 hours (doesn't react to the game closing).

## How it fits together

```
Fallout 76 + PriceScout mod
  writes   Data\modsdata\pricescout_history.json      (own observations, unchanged)
  reads    Data\modsdata\pricescout_community.json    (new, written by the client)
        │                                   ▲
        ▼  (game closed)                    │ (game closed)
Price Scout Sync (Tauri tray app)
        │ POST observations                 │ GET community data
        ▼                                   │
fo76.orboro.net Worker  ── D1 ──  cron: recalc prices, roll up, prune
        │
        └── /prices  public price guide (no vendor hashes)
```

### Data the server keeps (sketch)

```sql
install_keys     (key_hash PRIMARY KEY, ip_hash, created_at, revoked_at, sharing, sync_count)  -- store hashes, not the key or IP
observations     (id, language, item_key, vendor, price, count, menu_type, day, observed_at,
                  UNIQUE (language, item_key, vendor, price, day))      -- 90 days, then rolled up
observation_keys (observation_id, key_hash, PRIMARY KEY (observation_id, key_hash))   -- D28
item_prices      (language, item_key, sell, market, typical, low, high, vendors, contributors, updated_at)
daily_rollups    (language, item_key, day, low, lower_quartile, median, high, vendors)   -- kept forever
```

When two keys report the same (language, item, vendor, price, day), the observation is kept once and both keys are linked to it. D5's contributor count is the number of distinct keys (that pass D25) linked to the item's observations in the 30-day window.

### Community file (sketch)

```json
{
  "version": 1,
  "generated": 1764950400,
  "language": "en",
  "fields": ["time", "price", "count", "vendor", "menuType"],
  "items": { "Healing Salve (Forest)|0|0": [[1764900000, 50, 3, "c17", 3]] }
}
```

The `fields` order matches the mod's history entries, so the mod can reuse its existing price code. `vendor` is an opaque ID that is only unique within this file (D26). Each vendor appears once per item (D29). Only items that meet D5 are included.

## Constraints

- **xScal `modStorage`:** files live in `Data\modsdata\<name>.json`. Documents are limited to 20 MB and must be valid JSON. Names are lowercase `a-z 0-9 . _ -`, up to 64 characters. `Load` reads from disk each time, so a file the client writes while the game is closed is read at the next login.
- **xScal has no network API for mods today.** It only connects out for the Address Library check and Fallout Chat Mod's relay. Standalone mode depends on its author.
- **Item keys** are `name|level|stars` using the game's display names, the same key Better Containers uses. Names are localized.
- **Vendor field** is the mod's existing 32-bit djb2-style hash of the shop header text and menu subtype. It matches across players, and that is what lets the server count each shop once. The hash can't change without breaking that match. It stays on the server (D16, D26).
- **History file format** is version 1 with fields `[time, price, count, vendor, menuType]`, up to 200 entries per item, and entries pruned after 60 days.
- **Mods are PC only.** All PC players share one market, so no platform split is needed.
- **Cloudflare D1** has a 10 GB per-database limit. Workers on the free or paid plan have CPU limits, so the recalculation cron may need to process items in batches.
- **Existing stacks to reuse:** Astir (Tauri 2, React, Worker + D1, GitHub Releases auto-update) and Hidden Lodge (desktop client syncing to a Worker + D1 site, not syncing while the game runs). The orboro.net zone is already on Cloudflare.
- **The mod change ships as a normal PriceScout release** (Nexus and GitHub Releases), and it has to keep working with no community file present.

## Edge cases and failures

- **Game running at sync time:** the client waits and never writes to `modsdata`. Uploading only reads the history file, but should still wait for the game to exit so it reads a complete file.
- **History file unreadable or invalid:** skip the upload, keep the last upload point, and show the error in the client.
- **Mod's history pruned before upload** (client not run for 60+ days): those entries are gone. Upload what exists.
- **Server down or offline:** the client keeps the last good community file, retries with backoff, and shows the last sync time. The mod keeps using the existing file.
- **Revoked key:** the server rejects it with a clear error. The client says so and stops uploading. Downloads with a revoked key are a builder call; refusing them is fine.
- **Client clock wrong:** future or stale timestamps are dropped by D20.
- **Placeholder and free listings:** stored as uploaded, but left out of prices (D21), as the mod does.
- **Language not detected:** the client asks the player to pick it and stores the choice.
- **Community file write interrupted:** write to a temp file and rename, so the mod never reads a half-written file.
- **Community file grows toward the limit:** apply D19's cap. If it still exceeds about 5 MB, keep fewer vendors per item, oldest first, rather than dropping items.
- **The player's own shop:** the mod doesn't record it (it's not another player's vendor), so nothing changes.
- **Same shop, two keys, same day, different price** (the price changed during the day): both are stored. The server reduces them to the cheapest one for prices and the community file (D29).
- **Game language changed between syncs:** the entries in that window aren't uploaded (D30). The community file for the new language is downloaded at the next sync.
- **Many keys from one IP** (a shared household, or a faker): new keys over the daily limit are refused with a clear error. The admin report groups keys by IP hash.
- **New key:** it uploads normally, but doesn't count toward any item's 2-contributor threshold until D25's age and sync count are met.
- **Empty database or language:** the guide shows an empty state explaining how prices get there (install the mod and client).

## Open questions

- **Standalone mode via xScal:** depends on the xScal author adding an HTTP API for mods. It doesn't block v1; D18 keeps the door open.
- **Rate-limit numbers** (observations per key per day, requests per minute): set placeholder values and tune them once there's real traffic. Doesn't block the build.

## Left to the builder

- The website framework (Astro as Hidden Lodge uses, or React + Vite as Astir uses), styling and the chart library.
- URL scheme for item pages (item keys contain `|` and spaces).
- Exact API routes and payload field names, within D17 and D18.
- How install keys are generated and sent (header name, length). Store only a hash on the server.
- How the client detects the game language and watches for Fallout76.exe.
- Refresh interval while the game is closed ("every few hours").
- Client UI layout: status, last sync, sharing toggle, game folder, language.
- Cron schedule and batching for recalculation, rollups and pruning.
- How the hub landing page looks.
