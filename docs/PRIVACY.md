# Privacy and data handling

## Network behavior

GoodBar has no project-owned telemetry service enabled by default and does not send data to a GoodBar server. The app is not fully offline: the AI clients whose local records it reads run separately and may contact their own services, the optional OpenToken command-line tool has its own behavior and configuration, and clicking **测智** runs the local Codex CLI and makes up to three short Codex requests as described below. This project does not control or audit those other clients' network traffic.

## Local information the app reads

Features that read local activity are opt-in or can be disabled in the app. To display status, GoodBar may inspect:

- recent Codex rollout JSONL files under `~/.codex/sessions` for local activity and agent-speed information;
- if the optional "Devin 7d" item is enabled, the Devin desktop app's `~/Library/Application Support/Devin/User/globalStorage/state.vscdb`, opened read-only to read only the cached plan-info entry (`windsurf.reactSettings.cachedPlanInfoData:*`) for the weekly remaining percentage and reset time. By default GoodBar does not read the credential entries of that database and makes no network request for this item, so the value is only as fresh as the Devin app's own cache. Only if you turn on the separate, off-by-default "联网查询 Devin 额度" option (Settings → Display items, with a confirmation dialog) GoodBar additionally reads the access token and server URL from the `windsurfAuthStatus` entry of that database and, every 5 minutes, sends it in a `GetUserStatus` request to Devin's own https server (`windsurf.com` / `codeium.com` hosts only, redirects refused) to read the live weekly quota. The token is not refreshed, logged, stored elsewhere or sent to any other address; if the request fails GoodBar falls back to the local cache. Turning the option off stops all requests;
- WorkBuddy session logs under `~/.workbuddy-ai/projects` and `~/.workbuddy/projects`, read only for agent-speed estimates (output-token counts, model names, and timestamps);
- an OpenToken CLI result or its local cache for token totals, if OpenToken is installed.

Parsing rollout and WorkBuddy event JSONL means the app reads local records for activity and aggregate speed. Conversation history stays in the original tools. These files remain sensitive. Do not share session files or logs publicly.

## WorkBuddy accounts

**管理账号与额度…**, under **额度…**, uses the vendor’s browser authorization flow only when you explicitly choose to add or reauthorize a GoodBar account. Opening the panel only reads GoodBar-owned account records and the OpenCode Go key without showing Keychain authentication UI or making quota requests. Refresh uses GoodBar’s own sign-ins and sends assigned tokens only to the selected product’s official HTTPS endpoints. Account and quota requests refuse redirects. GoodBar renews its own WorkBuddy token if needed for an explicit refresh.

GoodBar saves each account’s tokens, server ID and last quota snapshot in a dedicated macOS Keychain item, keyed by product, user ID and team ID when supplied. The panel labels cached values when a refresh fails. The **移除…** action deletes that item. GoodBar uses a local lock file in its Application Support directory to keep two instances from renewing the same credential at once. The lock file contains no account data.

## AI tools

- GoodBar reads GPT/Codex quota cards from Magpie at the fixed loopback address `http://127.0.0.1:3425`. The cache read uses `GET /v1/magpie/quotas/cards`. A source refresh uses the account-scoped `POST /v1/magpie/quotas/refresh` route on the same host. The account identifier stays in memory for this loopback request, and the menu-bar selection stores a derived key. GoodBar uses no Magpie credentials, proxy or redirects for these requests. The displayed remaining percentage is 100 minus Magpie's used percentage.
- GoodBar displays the last available reading and its time. GoodBar keeps the derived account label and key, window percentages and times in local preferences so the panel can open from cache. The status popover checks for stale data when opened. A single-account refresh targets the named quota card, and the GPT/Codex refresh-all action targets its known accounts. Periodic refresh is off by default. GoodBar's selection controls which account appears in the menu bar. Magpie remains responsible for its existing sign-ins and quota reads. [Magpie's versioned cache and refresh implementation](https://github.com/yetone/magpie/blob/b98b066611fd1218ade4463920a62e169ef2976a/internal/gateway/gateway.go#L1779-L1936)
- The optional OpenCode Go meter stores the key you explicitly enter in a dedicated GoodBar Keychain item. It sends the key only to the documented OpenCode Go HTTPS usage endpoint. A Keychain item that cannot be accessed is shown separately from an unconfigured key. **移除密钥…** deletes GoodBar’s copy.

## Active Codex model check

Clicking **测智** in the AI speed card is an explicit network action. It invokes the locally installed Codex CLI with your existing Codex login and sends at most three short requests in `gpt-6.2-sol → alternate → gpt-6.2-sol` order. Each request is a fixed short greeting that asks for a two-line `你好` / `使用模型：<target>` reply, and the requests consume your Codex quota or rate limit. By default the requests go only to an official OpenAI HTTPS endpoint (`api.openai.com` or `chatgpt.com`). A configured loopback endpoint (`localhost`, `127.0.0.0/8`, or `::1`) is also allowed; non-loopback plaintext HTTP and arbitrary third-party HTTP(S) hosts are rejected before any model request, so your real Codex credentials are not sent to them.

The probe never modifies your personal Codex configuration, profiles or sessions. It creates a fresh temporary working directory and a fresh temporary `CODEX_HOME` under the per-user temporary directory with private `0700` permissions, and copies `auth.json` there as a read-only `0400` regular file instead of linking to the real login. The temporary session records and the read-only credential copy are removed when the check finishes, is cancelled, or times out; cancelling also terminates the child process group. On startup, GoodBar removes leftover probe directories from a previous crash or force-quit while preserving a live sibling probe. Check output is shown only as short fixed statuses such as “未发现异常”, “发现模式变化” or “无法判断”; prompts, replies, model identifiers, raw CLI output and credentials are not logged or displayed. The local-only session checks and upstream attribution are described in [Codex model switch integration](CODEX_MODEL_SWITCH_INTEGRATION.md).

## Local state and logs

Application settings and presets use `~/Library/Application Support/GoodBar`. Local diagnostic logs may be written under `~/Library/Logs/GoodBar` and by the optional system helper. Logs are intended for local troubleshooting and are not uploaded by GoodBar, but they may contain timestamps, event/error codes, process information, and paths. Inspect and redact them before sharing.

Fan control is a separate optional feature. The privileged helper is available only when the app confirms native Intel execution; it is not included or installed by the Apple silicon package. Its helper stores a restricted client policy and recovery state for its own operation. See [installation and removal](INSTALLATION.md); uninstall only through the app so the helper can attempt to restore automatic fan control.

## Permissions and private APIs

Global Touch Bar presentation and AppleSMC sensor access rely on private macOS interfaces. Behavior can change without notice. The fan helper requires administrator authorization only when you choose to install/update it. Do not grant unrelated permissions to make an unsupported machine work.

Sending play/pause requires macOS Accessibility permission to post a system-defined media event. GoodBar requests this permission only when you click the play/pause control. If permission is denied, it does not post the event and offers an Accessibility settings link in the controls panel. A successful event submission does not guarantee that a particular media player responds; playback has not been validated on a physical target Mac.

## Privacy choices

- Disable optional usage or speed items in the app if you do not want it to inspect local session records.
- Do not install the privileged fan helper unless you intend to test fan control.
- Review diagnostic material before attaching it to a public issue.
