<div align="center">

# GoodBar

**Version 0.6.5 · build 24 · experimental preview**

[![License: MIT](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/platform-macOS%2013%2B-lightgrey)](docs/COMPATIBILITY.md)
[![Architecture](https://img.shields.io/badge/arch-Intel%20·%20Apple%20Silicon-blue)](docs/BUILDING.md)
[![Status](https://img.shields.io/badge/status-experimental%20preview-orange)](#project-status)

**AI activity, selected system metrics, and everyday controls in the macOS menu bar — and on supported hardware, the Touch Bar.**

[Install](#install) · [What it does](#what-it-does) · [Build from source](#build-from-source) · [Privacy](#privacy-and-security) · [简体中文](README.zh-CN.md)

</div>

---

GoodBar is an experimental macOS companion for Intel and Apple silicon Macs. Touch Bar availability depends on the Mac model, not on whether the processor is Intel or Apple silicon.

> **Repository status:** the source lives in the public [`macos-goodbar`](https://github.com/YiClaw/macos-goodbar) repository, and prebuilt packages are attached to [GitHub Releases](https://github.com/YiClaw/macos-goodbar/releases). Packages are ad-hoc signed and not notarized.

## Install

1. Download `GoodBar-0.6.5-<arch>.zip` from the [latest release](https://github.com/YiClaw/macos-goodbar/releases/latest) — `arm64` for Apple silicon, `x86_64` for Intel. Release assets are built by CI; verify the ZIP with its accompanying `.sha256` file (or `SHA256SUMS.txt`) before opening it.
2. Unzip and drag `GoodBar.app` into `/Applications`.
3. First launch: the package is ad-hoc signed and not notarized, so Gatekeeper may ask for confirmation — right-click the app and choose **Open**, or clear the quarantine attribute with `xattr -cr /Applications/GoodBar.app`.
4. See [installation and removal](docs/INSTALLATION.md) for details, including the optional fan helper.

## What it does

- **Smart menu bar** Choose 智能 in Settings → Display items → Menu bar width. An idle focus timer shows only 🍅. Running and paused timers retain the countdown. Quota items take priority when space is tight. Fresh readings show 🟠 at 20% or below and 🔴 at 10% or below. Selected temperatures collapse while normal and return to the layout on warnings or missing data.
- **On-demand monitoring** GoodBar remembers Touch Bar selections even on Macs without one. Those choices alone no longer start scripts, token counts, Devin quota checks, speed polling or sensors in menu-only mode. The main window and details panel request data while open. Hiding the timer leaves the focus session running.

- **Adaptive menu-bar width:** the summary auto-selects compact, standard, or full layout tiers based on screen width; pin 紧凑 / 标准 / 完整 per machine in the settings, and the change takes effect immediately.
- **Status details:** the menu-bar summary shows selected items in saved order and uses an overflow marker when space runs short. Left-click to see quota and reset times, copy today's exact token count, measure AI speed on demand, or see available system readings. Right-click or choose More to open the action menu. Manage scripts in Settings → Plugins and reload them from Diagnostics and Recovery.
- **GPT/Codex quotas:** left-click the GoodBar menu-bar item to see each account reported by local Magpie. Each card shows the five-hour and seven-day remaining percentages, reset times and reading time. The menu-bar summary shows both windows for the selected account when at least one Codex quota item is enabled. The selection affects display.
- **Quota management:** open **额度…** from the GoodBar app menu or the menu-bar item’s right-click menu. Expand other tool quotas in the left-click popover to see configured WorkBuddy and OpenCode Go balances. Use the popover to refresh one GPT/Codex account or all GPT/Codex accounts. Background refresh is off by default and has a saved interval. [AI tools data handling](docs/PRIVACY.md#ai-tools)
- **WorkBuddy account management.** In **AI 额度面板**, open **管理账号与额度…**. Select **添加账号…** under WorkBuddy or WorkBuddy AI, then choose the account on the official browser sign-in page. Refresh one account with **刷新** or all providers with **全部刷新**. Use **重新授权…** when its sign-in expires or **移除…** to delete its local GoodBar record. [WorkBuddy data handling](docs/PRIVACY.md#workbuddy-accounts)
- **App icon and Dock access:** restore the original black thumbs-up app icon. The app stays visible in the Dock in Touch Bar and menu-only modes; clicking its Dock icon reopens the main window, and the app menu opens display settings directly.
- **System controls:** a single tap on the Touch Bar item opens a native controls panel; a long press toggles mute directly. The panel provides a main-output volume slider, mute, play/pause, and a list of running apps. Play/pause posts a system-defined macOS media event. Clicking it requires Accessibility permission; macOS prompts for access, and the panel offers a link to Accessibility settings if access is denied. A player may ignore the event, and playback response has not been validated on a physical target Mac.
- **AI activity:** displays optional token totals through OpenToken and agent output-speed estimates from recent local session events. Press **测速** in the status details panel to measure once on demand, or select **AI 速度** under Settings → Display items to keep it live on the Touch Bar or menu bar. An optional **Devin 7d** item shows the weekly quota that the Devin desktop app caches locally. It appears in the menu bar as the Devin icon followed by the percentage and is off by default. The separate **联网查询 Devin 额度** setting requires confirmation and is off by default. When enabled, it uses the local Devin access token to check Devin's official service every five minutes and falls back to its cache on failure. [Local data handling](docs/PRIVACY.md#local-information-the-app-reads)
- **Touch Bar modes:** choose **Auto**, **On**, or **Off**. Auto is the default when no setting exists; it enables presentation for recognized supported models and stays menu-only for unsupported or unknown hardware. On cannot create a Touch Bar on a machine without one, and unsupported or unknown models remain menu-only; Off is menu-only. A mode change takes effect after restarting the app. The new `touchBarMode` preference takes precedence; a 0.1 `touchBarEnabled` value maps `true` to On and `false` to Off.
- **System status:** displays CPU, memory, pressure, and available temperature readings. On Apple silicon, CPU temperature is a system thermal-zone reading, not a physical-core temperature; some sensors may be unavailable.
- **Fan control:** the optional privileged helper is experimental and available only when GoodBar confirms native Intel execution. Physical fan writes have not been validated on a target machine. Apple silicon can show read-only fan data when available; the arm64 package does not contain or install the fan helper.
- **AI and System layouts:** built-in presets use `goodbar-layout` schema v2 for separate Touch Bar and menu layouts. Schema v1 bar-only presets remain importable and migrate their layout to both. Presets cannot execute scripts or change fan settings.
- **Pomodoro** works with or without a Touch Bar. In Settings → Display items, select Pomodoro in the menu-bar summary column and save. macOS positions the countdown as a separate menu-bar button. Click it to start, pause or resume. Right-click GoodBar to reset, take a short or long break, or configure completion reminders.

The global Touch Bar presenter and hardware sensors use macOS private interfaces. Their behavior can change across macOS releases and machines. This project is not a stable, feature-complete replacement for BetterTouchTool (BTT). HapticKey-inspired research has **not** been integrated: GoodBar does not promise Touch Bar or trackpad haptic feedback.

### Layout illustration

This is a text-only example of possible item types, **not a screenshot or a promise about order or live values**:

```text
[AI quota] [Token usage] [ChatGPT status] [CPU / memory] [Temperature] [System controls]
```

## Requirements

- A Mac with an Intel `x86_64` or Apple silicon `arm64` processor.
- macOS 13 or later.
- A recognized supported Mac model is required for Touch Bar presentation. Some Apple silicon models do have a Touch Bar: Apple lists it on the [13-inch MacBook Pro with M1 (2020)](https://support.apple.com/en-us/111893) and [13-inch MacBook Pro with M2 (2022)](https://support.apple.com/en-us/111869). This does not imply support or physical validation for every Apple silicon model. See [hardware compatibility](docs/COMPATIBILITY.md).
- For local builds: Xcode Command Line Tools and a Swift 5.9-or-newer toolchain.
- The app, its tests, and its build do not require Node.js. OpenToken is optional and is used only for its token totals; your OpenToken installation may itself require Node.js.

## Build from source

On macOS, from the repository root:

```sh
TEST_ARCH=arm64 /bin/zsh scripts/test-public.sh
/bin/zsh build-app.sh --arch arm64 --no-open
```

For an Intel build, use `TEST_ARCH=x86_64` and `--arch x86_64`. For a native local build, select the architecture matching the Mac. Without an explicit architecture, tests and builds use the native architecture. Packages are written under `dist/` in architecture-specific locations; CI builds each target on a matching runner. By default, local packages are ad-hoc signed for validation; they are not Developer ID signed or notarized. See [build and CI](docs/BUILDING.md) for artifact paths and runner details, and [installation and removal](docs/INSTALLATION.md) before installing the optional helper.

## Privacy and security

GoodBar has no project-owned telemetry service enabled by default, and it does not send data to a GoodBar server. That does **not** make it an offline application: integrations can read local app data and run optional local tools such as OpenToken, and those tools or the AI clients themselves may contact their own services.

Read the full [privacy and data handling notes](docs/PRIVACY.md) and [security reporting policy](SECURITY.md). Avoid sharing diagnostic logs or local status files without reviewing them first.

## Project status

This source preview is 0.6.5 build 24. Build locally or check the version on the release asset before installing. See [CHANGELOG.md](CHANGELOG.md) for the full history. Automated checks and GitHub publication are separate statuses, and automated checks do not establish physical Touch Bar presentation, player response, sensor coverage, or fan-write behavior. M1/M2 Touch Bar model examples are based on Apple specifications, not hardware acceptance of this app. Packages are ad-hoc signed and not notarized; check the [Releases page](https://github.com/YiClaw/macos-goodbar/releases) for publication status.

## Contributing

Bug reports, focused improvements, and documentation updates are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md). Do not attach private session data, credentials, or unredacted logs to a public issue. Report security issues using [SECURITY.md](SECURITY.md). For usage questions, see [SUPPORT.md](SUPPORT.md). The project is maintained in spare time, with no response SLA.

## License

Original GoodBar contributions are offered under the MIT License; see [LICENSE](LICENSE). The Stats-derived AppleSMC portions retain their separate MIT attribution in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md) and [Licenses/Stats-MIT.txt](Licenses/Stats-MIT.txt). The adapted `codex-model-switch` verification rules retain their MIT notice in [Licenses/codex-model-switch-MIT.txt](Licenses/codex-model-switch-MIT.txt). The project license does not automatically relicense third-party material.
