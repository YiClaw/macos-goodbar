# Changelog

User-visible changes for each release are listed here.

## Unreleased

### 0.6.5 (build 24)

- Security: the active “测智” probe now rejects non-loopback plaintext HTTP, arbitrary third-party HTTP(S) hosts, embedded URL credentials, queries, fragments, unsupported schemes and host-confusion variants before login preflight or any model request. It allows only loopback (`localhost`, `127.0.0.0/8`, `::1`) and official OpenAI HTTPS hosts (`openai.com` / `chatgpt.com` and their subdomains). Real Codex credentials are never forwarded to a configured third-party host. Synthetic coverage verifies malicious, plaintext and third-party URL rejection while keeping loopback HTTP and official OpenAI HTTPS usable.
- Security: temporary probe credentials no longer use a writable symlink to the real `auth.json`. Each run uses a private `0700` temporary directory containing a read-only `0400` credential copy that is removed on normal completion, cancellation and timeout; startup cleanup removes leftover probe directories from a dead process or aged crash residue while preserving live sibling probes. Synthetic tests assert regular-file permissions, read-only behavior, real `auth.json` isolation and cleanup on all paths.
- Hardened model selection: catalog entries with control characters or unsafe model IDs are ignored, detector input rejects control characters in model IDs, and catalog metadata is limited to regular files of at most 4 MiB.
- Added `uy6i/codex-model-switch` commit `57c4bf9` MIT attribution in `THIRD-PARTY-NOTICES.md` and `Licenses/codex-model-switch-MIT.txt`.
- Updated `docs/PRIVACY.md` to explain that clicking “测智” invokes the local Codex CLI, sends up to three short fixed greetings that consume quota to official OpenAI or allowed loopback endpoints, uses a temporary session and removes it on cancel/cleanup.
- Unified the 0.6.5 / build 24 version metadata, default `dist/` build output, manifest/checksum names, `scripts/promote-release.sh`, CI artifacts and `docs/BUILDING.md`. Added `.workbuddy-ai/`, `dist-*/`, artifact, log, JSONL, local config and key patterns to `.gitignore`; the public source branch contains no local memory, credentials or build outputs.
- Wired `scripts/test-codex-model-switch.sh` into `scripts/test-all.sh` and CI, and replaced developer-specific paths and environment names in public docs, tests and test scripts with generic examples.

### 0.6.4 (build 23)

- Fixed active “测智” primary-model selection to `gpt-6.2-sol`, independent of the user's Codex default or profile model. The probe keeps the user's configuration untouched and never edits `~/.codex/config.toml`.
- Kept the alternate model selected from the official visible/plan-eligible catalog by priority, skipping the primary model; the probe sequence is now `gpt-6.2-sol → alternate → gpt-6.2-sol`.
- If `gpt-6.2-sol` is absent from the available catalog (including hidden-only or missing-catalog cases), the probe stops before any model request and reports the redacted state “主模型不在可用目录”. A failed primary request reports “主模型不可用（退出码 N）” and never silently falls back to another primary model.
- Changed active “测智” to run the three minimal greetings in one fresh, temporary, non-personal Codex session (`codex exec` followed by `codex exec resume` in an isolated temporary `CODEX_HOME` with an `auth.json` symlink; no personal config or session is modified) and then verify that session's JSONL instead of treating request completion as success. Each round must contain the expected `turn_context.model` and `token_usage_record.model`, the matching parent `<source_thread_id>` delegation marker and `【独立工作会话｜问候 N/3】` marker in the recorded user message, `task_complete`, and the exact two-line `你好` + `使用模型：<target>` reply. Only three passing rounds show “未发现异常”; missing records/fields show “无法判断”, and model/marker/reply mismatches show “发现模式变化”. The temporary session and auth symlink are removed afterward; prompts, replies, tokens and credentials are never logged or shown.
- Verified the installed Codex CLI `0.180.0-alpha.5.1` with one authorized minimal real probe: observed `--model` order `gpt-6.2-sol`, `gpt-6.3-astra`, `gpt-6.2-sol`; `status=succeeded`, 3 launched requests in one temporary session, exit 0 each, per-request durations 11,437 ms / 7,896 ms / 8,810 ms, total 28,510 ms. All three session-record verification rounds passed with only redacted fields emitted.
- Expanded fake-CLI coverage for the fixed primary, catalog-priority alternate, profile/default override resistance, missing/hidden/empty catalog, no-alternate catalog, primary failure on the first and third requests, backup failure, timeout, isolated session resume, session-record field/marker/reply mismatches, missing session fields and redaction.

### 0.6.3 (build 22)

- Verified the real one-click path with the installed Codex CLI 0.180.0-alpha.5.1: one authorized diagnostic single request completed in 3.34 seconds, then the full production probe completed primary → alternate → primary in 9.6 seconds (3.44 s, 3.25 s, 2.86 s per request; three launched requests, 9,646 ms probe total) with no timeout.
- Passed `approval_policy="never"` explicitly to the isolated CLI invocation, removing the non-interactive approval warning while keeping the read-only sandbox.
- Stop a CLI invocation as soon as it announces its own transport reconnect loop, reporting a bounded network failure instead of waiting for the per-request deadline or allowing silent retries.
- Added synthetic coverage for the approval override and early reconnect-loop termination.

### 0.6.2 (build 21)

- Fixed active “测智” routing: because the probe isolates user configuration, it now forwards the current Codex `openai_base_url` through a temporary provider and preserves `model_catalog_json`, so it follows the configured local route instead of falling back to a default endpoint.
- Disabled provider request and stream retries and WebSockets for probe runs; each probe now exits after its own request fails instead of silently retrying beyond the three-request budget.
- Increased the default limits to 10-second login preflight, 60-second per-request timeout and 180-second total timeout to tolerate CLI cold start, while keeping cancellation and whole-process-group termination.
- Added fixed stage progress (“检查登录”, “读取模型配置”, “准备隔离目录”, “第 N/3 次短请求”) and a cancel control in the card, plus redacted per-request and total durations in diagnostics.
- Added fake-CLI and local-mock coverage for forwarding the configured route, empty stdin, approval options, no-retry behavior, process-group termination, cancellation, nonzero exits and redacted diagnostics.

### 0.6.1 (build 20)

- Made one-click “测智” use the installed Codex CLI by fixed executable paths independent of GUI `PATH`, with a sanitized child environment and explicit default-home selection for nested agent sessions.
- Added redacted launch, exit, signal and launched-request diagnostics to OSLog and the card; added login preflight plus bounded per-request, overall, cancellation and deduplication handling.
- Isolated each probe with `--ignore-user-config --ignore-rules --no-read-memories --ephemeral`, a read-only sandbox and an empty temporary directory; model choices come from current configuration and official catalog metadata without showing identifiers in the UI.
- Expanded fake-CLI coverage for sanitized environment, fixed options, unauthenticated state, nonzero/network/quota/signal exits, missing or invalid executables, timeouts, cancellation and repeated clicks.

### 0.6.0 (build 19)

- Replaced local-history-only “测智” with up to three one-click Codex CLI requests in primary → alternate → primary order, using ephemeral mode, a fixed short prompt, an empty temporary directory, and a read-only sandbox.
- Added bounded request/overall timeouts, cancellation, click deduplication, redacted login/quota/exit states, and fake CLI coverage without real quota use.

### 0.5.4 (build 18)

- Added redacted stage and error-code diagnostics for local model checks.
- Reported real-session discovery with no usable metadata as data-insufficient/no-usable-session; added a production button regression check against real local metadata.

### 0.5.3 (build 17)

- Fix one-click “测智” discovery when `CODEX_HOME` points to an empty directory by also checking the default `~/.codex` home. Treat legal Codex JSONL rows without `payload` as auxiliary records, read bounded session tails, enforce the scan timeout while parsing, and show distinct no-data, unsupported-format, read, parse, timeout and local-pattern results.
- Keep local model-field mismatches labeled as local record changes; they do not establish a server-side downgrade.

### 0.5.2 (build 16)

- Add a one-click “测智” action beside “测速” in the AI 速度 card. It selects the newest locally available Codex session with enough metadata, reports only a local pattern result, and never asks for session IDs or claims a server-side downgrade.
- Keep the AI tools window focused on quota management and remove the former model-check tab as a top-level entry.

### 0.5.1 (build 15)

- Add "模型核验" to the AI tools window to inspect local Codex session fields for the primary → alternate → primary model sequence, using a bundled detector that reads only synthetic or user-selected local JSONL sessions and reports explicit missing-input, not-found, parse-failure, timeout, cancellation, and rule-change states without claiming the remote service has downgraded.

### 0.5.0 (build 14)

- Keep enabled Codex quota items first in the menu-bar summary so their percentages sit beside the Codex icon regardless of the saved display order.
- Show the standalone 5h menu-bar item as only its remaining percentage, matching the compact 7d item; the reset clock remains in the combined summary, details panel and Touch Bar text.
- Show the quota forecast section only when forecast data is available, keeping the status details layout unchanged before history has been collected.
- Pomodoro durations are customizable (focus, short break, long break) and persist across launches; today and lifetime focus minutes are now tracked alongside completion counts.
- New quota forecast in the status details panel: estimates burn rate over the 5h and 7d windows, projects remaining quota at reset, and recommends a burn rate so you can use up 90% of the quota before it resets. History is stored locally in `~/Library/Application Support/GoodBar/quota-history.json` with no network requests beyond what the existing quota monitor already makes.

### 0.4.0 (build 11)

- Add an optional smart menu-bar layout that gives quota readings priority, collapses the idle tomato and healthy temperature readings, and warns on low quota.
- Manage display selections in Settings. Keep the saved Touch Bar layout when hardware is unavailable. Run background readers and scripts only for active surfaces, pause polling during sleep and refresh on wake.
- Use the same activity plan for startup, display changes, preset import and configuration reload.

### Earlier previews

- In 0.3.6 build 10, Pomodoro works on Macs without a Touch Bar and when Touch Bar mode is Off. Click the countdown to start, pause or resume. The main window and right-click menu keep their controls when the countdown is hidden.

- Simplify the menu bar interface: the right-click menu focuses on actions, the Settings window has a Plugins tab, and the left-click panel shows quota, copyable token totals, on-demand speed, and system metrics when available.

- Unify every name as GoodBar. The main executable, sensor executable, fan helper, icon file and Swift package are now `GoodBar`, `GoodBarSensors` and `GoodBarFanHelper`. The bundle ID is `io.github.yihuirui.goodbar` and the fan helper service ID is `io.github.yihuirui.goodbar.fan-helper`. Settings and logs live under `~/Library/Application Support/GoodBar` and `~/Library/Logs/GoodBar`, and the helper's system files under `/Library/.../GoodBar`. The layout preset schema is `goodbar-layout`; presets exported under `goodtouchbar-layout` still import. Existing installs migrate on their own: the first launch moves the old settings and log folders (files already present in the new folder are never overwritten) and copies the old preferences, including the menu bar item state, once. `scripts/install-autostart.sh` replaces an old login item and `scripts/uninstall-autostart.sh` removes either one. The Intel fan helper installer and uninstaller restore fans through, stop and remove an old `goodtouchbar` helper before or while they handle the new one; the old helper's logs under `/Library/Logs/GoodTouchBar` are left in place. macOS treats the new bundle ID as a new app, so permissions granted to the old build, such as notifications, may need to be granted again, and an old fan helper must be removed by installing or uninstalling the fan helper from the new build.
- Remove WorkBuddy monitoring and automatic retry: in most environments its background channel could not start, and it relied on an unauthenticated local debugging port. The `workbuddy.status` item, its Touch Bar button, the "WB状态" menu line, the "WB AI 重试" submenu (开始监控 / 更新会话 / 停止监控), the bundled Node.js scripts and the Node.js 22 requirement are gone. Existing configurations are migrated once (`workbuddyMonitorRemovalVersion` 1, backup `plugins.json.before-remove-workbuddy-monitor`): `workbuddy.status` is removed from every saved list; older exported presets that list it import without it. The status details panel drops the 活动状态 section (ChatGPT and WorkBuddy cards and the three monitor buttons), so AI 速度 now follows 今日 Token. The ChatGPT status item (`gpt.status`) and the WorkBuddy log source for AI speed are unchanged. If a monitor started by an older version is still running, stop it there before upgrading, or create `~/Library/Application Support/GoodTouchBar/WorkBuddyRetry/background-stop` to ask it to exit.
- AI speed is now on-demand instead of always-on. The 3-second scan of `~/.codex/sessions`, `~/.workbuddy-ai/projects` and `~/.workbuddy/projects` no longer starts at launch; it runs only while "AI 速度" (`agent.speed`) is ticked for the menu-bar summary, or for the Touch Bar while the Touch Bar is actually in use. The item is no longer part of the default layout but stays selectable under Settings → Display items. Existing configurations are migrated once (`agentSpeedVersion` 2): `agent.speed` is removed from the saved Touch Bar and menu-bar lists, and ticking it again afterwards is kept.
- The status details panel gains an "AI 速度" section between 活动状态 and 系统概览. Press "测速" to read the latest output speed of Codex and WorkBuddy once on a background queue (button shows "测速中…" meanwhile); each source with data shows its speed, otherwise the panel says "最近没有可测的 AI 输出记录", with a "测于 HH:mm:ss" stamp. Press again to re-measure; the last result is kept after the panel closes, and the Touch Bar speed button still refreshes manually.
- Add an opt-in "联网查询 Devin 额度" setting (off by default, confirmation dialog) for the Devin 7d item. When on, GoodBar reads the access token the Devin app stores locally and queries Devin's own `GetUserStatus` endpoint every 5 minutes for the live weekly quota instead of waiting for the Devin app to refresh its cache. The token is only sent to allow-listed https `windsurf.com` / `codeium.com` hosts (redirects refused), is never refreshed or logged, and any failure falls back to the local cache. See `docs/PRIVACY.md`.
- Add an optional "Devin 7d 额度" item (`devin.usage7d`) that shows the Devin weekly remaining quota and reset time, like the Codex 7d item. It reads the plan info cached by the Devin desktop app (read-only, no network or credentials), is off by default, and marks data stale after 12 hours or shows "待更新" once the cached weekly window has reset. Enable it under Settings → Display items for the Touch Bar and/or menu-bar summary.
- Menu-bar summary: the standalone Codex 7d value now shows only the remaining percentage (no "7d余" label) beside the Codex icon, and the Devin value shows the Devin icon followed by its percentage instead of the "Devin 7d余" text, which keeps the summary shorter. The Touch Bar items keep their text labels.

## 0.3.6 (build 9) — adaptive menu-bar width, quota split, Apple-grid icon

- Menu-bar summary width now adapts to the display: on narrow screens (below 1600 pt logical width) the summary switches to a compact layout, mid-size displays use a standard width, and wide displays keep the previous full layout. A new "菜单栏宽度" setting (设置 → 显示项目) lets you pin 紧凑 / 标准 / 完整 per machine, overriding the automatic choice; the change takes effect immediately.
- The combined quota item ("7 天额度") is split into two independent items: "5h 额度" (five-hour window, keeps the `gpt.usage` key) and a new "7d 额度" (`gpt.usage7d`). Each can be toggled for the Touch Bar and the menu-bar summary separately, and each shows only its own window. Existing configurations are migrated once: `gpt.usage7d` is inserted right after `gpt.usage` so the visible content stays the same until you untick one of them.
- The Dock icon now follows the Apple macOS icon grid: an 824×824 continuous-corner squircle centred on a 1024×1024 canvas with transparent margins, instead of the previous full-bleed rounded square, so it matches neighbouring icons in size and corner shape.
- The app is renamed to "GoodBar": the bundle folder, display name, installer zip and user-facing copy now say GoodBar. The bundle identifier (`io.github.yihuirui.goodtouchbar`) and internal type names are unchanged, so settings and the fan helper keep working across the rename.

## 0.3.5 (build 8) — Codex status icon and reset clock

- Restore the original full-color Codex status icon when quota is selected; keep the black thumbs-up Dock icon unchanged.
- Show the five-hour quota's absolute local reset time, with tomorrow/date labels across calendar days. Unknown and expired times remain explicit, and stale data stays marked.
- Preserve 12 pt white status text and at least three selected summary items; widen the measured ceiling modestly for the longer time label.
- Bundle verification checks the copied Codex PNG byte-for-byte against the original resource.

## 0.3.4 (build 7) — experimental preview

- Render the status summary as a full-color image inside the native status button so menu-bar vibrancy cannot recolor the fixed white 12 pt text.
- Preserve the compact two-window Codex quota, readable three-item layout, accessibility value, and native left/right status actions.
- Verify real `NSStatusBarButton` raster output across Aqua, Dark Aqua, Vibrant Light and Vibrant Dark appearances on gray backgrounds.

## 0.3.3 (build 6) — experimental preview

- Render status values in fixed white 12 pt text and allow a roomy item width so at least three selected values remain readable.
- Give the selected Codex quota a compact five-hour and weekly percentage summary; keep reset details, stale state, and unavailable state available.
- Preserve quota visibility when it appears later in the saved selection order, while retaining relative order for other selected items and bounding long custom values with ellipses.

## 0.3.2 (build 5) — experimental preview

- Restore the original black thumbs-up bundle and Dock icon, and make menu-only launches available from the Dock.
- Show checkbox-selected menu values beside the status icon in saved order, cap the item width, and keep an icon-only state when no menu values are selected.
- Keep left-click status details and right-click full-menu actions, with display settings reachable from the Dock-opened window and app menu.

## 0.3.1 (build 4) — experimental preview

- Refine the native status details hierarchy using Hallmark and Impeccable design guidance: quieter grouping, clearer quota and token information, and more distinct WorkBuddy actions.
- Preserve existing data sources, refresh cadence, action confirmations, and hardware capability checks.
- Keep design-tool downloads outside the published source and application packages; no new runtime dependency is required.

## 0.3.0 (build 3) — experimental preview

- Replace the primary status-item text menu with a native details popover: separate five-hour and weekly quota cards, today's token usage, AI state, and a compact system overview.
- Keep the complete action menu accessible with a right click and the details panel's More entry; group diagnostics separately from everyday actions.
- Use existing monitoring snapshots for presentation; opening the panel does not start WorkBuddy retry or install a fan helper.
- Retain menu-only and Touch Bar modes, Apple silicon read-only fan policy, and separate native packages.

## 0.2.0 (build 2) — experimental preview

Released as an [experimental preview](https://github.com/yihuirui/macos-goodbar/releases/tag/v0.2.0), with native Apple silicon support alongside Intel.

- Add Auto, On, and Off Touch Bar modes with model allowlist detection and conservative menu-only behavior for unsupported or unknown models.
- Add Apple silicon CPU, memory, thermal-zone, AI activity, and menu-only support; keep fan readings read-only and omit the fan helper from arm64 packages.
- Add separate Touch Bar and menu layouts in `goodtouchbar-layout` schema v2 while retaining schema v1 import compatibility.
- Prepare separate native `x86_64` and `arm64` packages and CI jobs.

Automated checks do not establish physical Touch Bar presentation, player response, Apple silicon sensor coverage, or fan-write validation. See [README.md](README.md) for current release boundaries.

## 0.1.0 (build 1) — release preparation

This source package is being prepared for its first public release. No release artifact has been published.

- Prepare AI and System layout presets with the `goodtouchbar-layout` schema v1.
- Add a native system-controls panel for output volume, mute, play/pause, and app switching.
- Keep AI quota, optional token usage and output-speed estimates, WorkBuddy status/retry, system metrics, and experimental Intel fan control in clearly separated feature areas.
- Begin preparing an Intel `x86_64` macOS 13+ build and public contribution/security documentation.

This entry describes the 0.1.0 release target; automated checks do not establish real Touch Bar, OS-compatibility, or fan-write validation. See [README.md](README.md) for current release boundaries.
