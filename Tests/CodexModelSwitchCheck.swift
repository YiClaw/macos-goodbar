import Foundation

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fatalError(message) }
}

private func event(_ type: String, _ payload: [String: Any]) -> String {
    let object: [String: Any] = ["type": type, "payload": payload]
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return String(decoding: data, as: UTF8.self)
}

private func bareEvent(_ type: String) -> String {
    let data = try! JSONSerialization.data(withJSONObject: ["type": type], options: [.sortedKeys])
    return String(decoding: data, as: UTF8.self)
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [CodexProbeProgress] = []

    func append(_ value: CodexProbeProgress) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }

    var snapshot: [CodexProbeProgress] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}

private func processExists(_ pid: pid_t) -> Bool {
    kill(pid, 0) == 0 || errno == EPERM
}

private func fixture(_ root: URL, valid: Bool = true, repeated: Int = 0) throws -> URL {
    let sessions = root.appendingPathComponent("sessions/2026/12")
    try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
    let worker = "worker-fixture"
    let path = sessions.appendingPathComponent("rollout-\(worker).jsonl")
    // Current Codex JSONL also contains rows such as world_state without payload.
    var rows = [bareEvent("world_state"), event("session_meta", ["id": worker])]
    let models = ["model-a", "model-b", "model-a"]
    for (index, model) in models.enumerated() {
        let turn = "turn-\(index + 1)"
        rows.append(event("event_msg", ["type": "task_started", "turn_id": turn]))
        rows.append(event("turn_context", ["turn_id": turn, "model": model]))
        let marker = "<source_thread_id>parent-fixture</source_thread_id><input>【独立工作会话｜问候 \(index + 1)/3】</input>"
        rows.append(event("event_msg", ["type": "item_completed", "turn_id": turn,
                                         "item": ["kind": "delegation", "namespace": "codex_app", "output": marker]]))
        rows.append(event("token_usage_record", ["turn_id": turn, "model": valid ? model : "wrong-model"]))
        rows.append(event("event_msg", ["type": "task_complete", "turn_id": turn,
                                         "last_agent_message": "你好\n使用模型：\(model)"]))
    }
    for _ in 0..<repeated { rows.append(event("event_msg", ["type": "noise"])) }
    try (rows.joined(separator: "\n") + "\n").data(using: .utf8)!.write(to: path)
    return path
}

@main
struct CodexModelSwitchCheck {
    static func main() async throws {
let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("GoodBar-CodexSwitch-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
let input = CodexModelSwitchInput(codexHome: root, workerID: "worker-fixture", parentID: "parent-fixture", primaryModel: "model-a", alternateModel: "model-b")
let detector = CodexModelSwitchDetector()
var runGate = CodexModelSwitchRunGate()
expect(runGate.begin(), "first one-click run should acquire the gate")
expect(!runGate.begin(), "consecutive clicks should not start a second scan")
runGate.finish()
expect(runGate.begin(), "a later click should run after completion")
runGate.finish()
let baseFixturePath = try fixture(root)
expect(detector.detect(input).status == .succeeded, "valid fixture should pass")
expect(detector.detectLatest(home: root).status == .succeeded, "automatic latest-session selection should pass")
let archivedRoot = root.appendingPathComponent("archived-home")
let archivedDirectory = archivedRoot.appendingPathComponent("archived_sessions/2026/12")
try FileManager.default.createDirectory(at: archivedDirectory, withIntermediateDirectories: true)
try FileManager.default.copyItem(at: baseFixturePath, to: archivedDirectory.appendingPathComponent("rollout-worker-fixture.jsonl"))
expect(detector.detectLatest(home: archivedRoot).status == .succeeded,
       "archived_sessions layout should be supported")
let emptyOverride = root.appendingPathComponent("empty-override")
try FileManager.default.createDirectory(at: emptyOverride, withIntermediateDirectories: true)
expect(detector.detectLatest(roots: [emptyOverride, root]).status == .succeeded,
       "automatic discovery should fall back when CODEX_HOME has no sessions")
let _ = try fixture(root, valid: false)
expect(detector.detect(input).status == .anomaly, "model mismatch should be anomaly")
expect(detector.detectLatest(home: root).status == .anomaly, "automatic selection should report a local model mismatch")
let missing = CodexModelSwitchInput(codexHome: root, workerID: "", parentID: "parent-fixture", primaryModel: "model-a", alternateModel: "model-b")
expect(detector.detect(missing).status == .missingInput, "missing input should be explicit")
let absent = CodexModelSwitchInput(codexHome: root, workerID: "absent", parentID: "parent-fixture", primaryModel: "model-a", alternateModel: "model-b")
expect(detector.detect(absent).status == .notLoggedIn, "absent local session should be explicit")
let emptyRoot = root.appendingPathComponent("empty-home")
try FileManager.default.createDirectory(at: emptyRoot, withIntermediateDirectories: true)
expect(detector.detectLatest(home: emptyRoot).status == .notLoggedIn, "no local records should be explicit")
expect(CodexModelSwitchStatus.notLoggedIn.compactMessage == "需要先登录 Codex",
       "active probe login state should be explicit")
let unsupportedRoot = root.appendingPathComponent("unsupported-home")
let unsupportedSessions = unsupportedRoot.appendingPathComponent("sessions/2026/12")
try FileManager.default.createDirectory(at: unsupportedSessions, withIntermediateDirectories: true)
try Data((event("session_meta", ["id": "other"]) + "\n").utf8)
    .write(to: unsupportedSessions.appendingPathComponent("rollout-other.jsonl"))
expect(detector.detectLatest(home: unsupportedRoot).status == .unsupportedFormat,
       "session files without the required metadata should be distinguished from no data")
expect(CodexModelSwitchStatus.unsupportedFormat.compactMessage == "数据不足 / 暂无可测会话",
       "unsupported session structure should explain that no usable session is available")
let malformed = root.appendingPathComponent("sessions/2026/12/rollout-bad.jsonl")
try Data("{not-json}\n{also-bad}\n".utf8).write(to: malformed)
let badInput = CodexModelSwitchInput(codexHome: root, workerID: "bad", parentID: "parent-fixture", primaryModel: "model-a", alternateModel: "model-b")
expect(detector.detect(badInput).status == .parseFailed, "malformed records should fail closed")
let unreadableHome = root.appendingPathComponent("unreadable-home")
let unreadableSessions = unreadableHome.appendingPathComponent("sessions/2026/12")
try FileManager.default.createDirectory(at: unreadableSessions.appendingPathComponent("rollout-unreadable.jsonl"), withIntermediateDirectories: true)
let unreadableInput = CodexModelSwitchInput(codexHome: unreadableHome, workerID: "unreadable", parentID: "parent-fixture", primaryModel: "model-a", alternateModel: "model-b")
expect(detector.detect(unreadableInput).status == .readFailed, "unreadable session should have a distinct status")
expect(CodexModelSwitchStatus.readFailed.compactMessage == "会话读取失败",
       "read errors should have a specific redacted status")
expect(CodexModelSwitchStatus.anomaly.compactMessage == "发现模式变化",
       "local model differences should be described as a local pattern change")
expect(CodexModelSwitchStatus.parseFailed.compactMessage == "记录格式错误", "parse failure should show a concrete redacted reason")
expect(CodexModelSwitchStatus.timedOut.compactMessage == "检测超时", "timeout should show a concrete redacted reason")
let _ = try fixture(root, repeated: 30_000)
expect(detector.detect(input, timeout: 0.000_001).status == .timedOut, "long read should expose timeout")
expect(detector.detectLatest(home: root, timeout: 0.000_001).status == .timedOut, "automatic scan should expose timeout")
let cancelled = Task { () -> CodexModelSwitchResult in
    await detector.run(input, timeout: .seconds(30))
}
cancelled.cancel()
let cancelledResult = await cancelled.value
expect(cancelledResult.status == .cancelled, "cancelled run should be explicit")

let probeHome = root.appendingPathComponent("probe-home")
let probeConfig = probeHome.appendingPathComponent(".codex")
try FileManager.default.createDirectory(at: probeConfig.appendingPathComponent("sessions/2026/12"), withIntermediateDirectories: true)
let catalogURL = probeConfig.appendingPathComponent("catalog.json")
let catalog: [String: Any] = ["models": [
    ["slug": "proxy/fast-alias", "priority": 0, "visibility": "list", "supported_in_api": true],
    ["slug": "hidden-test", "priority": 0, "visibility": "hide", "supported_in_api": true, "available_in_plans": ["plus"]],
    ["slug": "gpt-6.3-astra", "priority": 1, "visibility": "list", "supported_in_api": true, "available_in_plans": ["plus"]],
    ["slug": "gpt-6.2-sol", "priority": 2, "visibility": "list", "supported_in_api": true, "available_in_plans": ["plus"]],
    ["slug": "primary-test", "priority": 3, "visibility": "list", "supported_in_api": true, "available_in_plans": ["plus"]],
    ["slug": "backup-test", "priority": 4, "visibility": "list", "supported_in_api": true, "available_in_plans": ["plus"]],
]]
try JSONSerialization.data(withJSONObject: catalog).write(to: catalogURL)
let configText = """
model_provider = "openai"
openai_base_url = "http://127.0.0.1:3425"
model = "primary-test"
model_reasoning_effort = "persistent"
model_verbosity = "high"
model_catalog_json = "\(catalogURL.path)"
[profiles.backup]
model = "backup-test"
"""
try Data(configText.utf8).write(to: probeConfig.appendingPathComponent("config.toml"))
let realAuthURL = probeConfig.appendingPathComponent("auth.json")
let realAuthFixture = Data(#"{"tokens":"fixture-credential-not-a-real-secret"}"#.utf8)
try realAuthFixture.write(to: realAuthURL)
try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: realAuthURL.path)
let probeBase = root.appendingPathComponent("GoodBar-Codex-Probe")
let explicitCodexHome = root.appendingPathComponent("explicit-codex-home")
try FileManager.default.createDirectory(at: explicitCodexHome, withIntermediateDirectories: true)
let explicitConfigText = """
model = "primary-test"
model_catalog_json = "\(catalogURL.path)"
[profiles.backup]
model = "backup-test"
"""
try Data(explicitConfigText.utf8).write(to: explicitCodexHome.appendingPathComponent("config.toml"))

let missingPrimaryHome = root.appendingPathComponent("missing-primary-home")
try FileManager.default.createDirectory(at: missingPrimaryHome, withIntermediateDirectories: true)
let missingPrimaryCatalogURL = missingPrimaryHome.appendingPathComponent("catalog.json")
let missingPrimaryCatalog: [String: Any] = ["models": [
    ["slug": "gpt-6.3-astra", "priority": 1, "visibility": "list", "supported_in_api": true, "available_in_plans": ["plus"]],
    ["slug": "gpt-6.1-terra", "priority": 2, "visibility": "list", "supported_in_api": true, "available_in_plans": ["plus"]],
]]
try JSONSerialization.data(withJSONObject: missingPrimaryCatalog).write(to: missingPrimaryCatalogURL)
let missingPrimaryConfig = """
model = "gpt-6.3-astra"
openai_base_url = "http://127.0.0.1:3425"
model_catalog_json = "\(missingPrimaryCatalogURL.path)"
"""
try Data(missingPrimaryConfig.utf8).write(to: missingPrimaryHome.appendingPathComponent("config.toml"))

let hiddenPrimaryHome = root.appendingPathComponent("hidden-primary-home")
try FileManager.default.createDirectory(at: hiddenPrimaryHome, withIntermediateDirectories: true)
let hiddenPrimaryCatalogURL = hiddenPrimaryHome.appendingPathComponent("catalog.json")
let hiddenPrimaryCatalog: [String: Any] = ["models": [
    ["slug": "codex/gpt-6.2-sol", "priority": 0, "visibility": "hide", "supported_in_api": true, "available_in_plans": ["plus"]],
    ["slug": "gpt-6.3-astra", "priority": 1, "visibility": "list", "supported_in_api": true, "available_in_plans": ["plus"]],
]]
try JSONSerialization.data(withJSONObject: hiddenPrimaryCatalog).write(to: hiddenPrimaryCatalogURL)
let hiddenPrimaryConfig = """
model = "codex/gpt-6.2-sol"
openai_base_url = "http://127.0.0.1:3425"
model_catalog_json = "\(hiddenPrimaryCatalogURL.path)"
"""
try Data(hiddenPrimaryConfig.utf8).write(to: hiddenPrimaryHome.appendingPathComponent("config.toml"))

let noCatalogHome = root.appendingPathComponent("no-catalog-home")
try FileManager.default.createDirectory(at: noCatalogHome, withIntermediateDirectories: true)
let noCatalogConfig = """
model = "gpt-6.2-sol"
openai_base_url = "http://127.0.0.1:3425"
"""
try Data(noCatalogConfig.utf8).write(to: noCatalogHome.appendingPathComponent("config.toml"))

let noAlternateHome = root.appendingPathComponent("no-alternate-home")
try FileManager.default.createDirectory(at: noAlternateHome, withIntermediateDirectories: true)
let noAlternateCatalogURL = noAlternateHome.appendingPathComponent("catalog.json")
let noAlternateCatalog: [String: Any] = ["models": [
    ["slug": "gpt-6.2-sol", "priority": 2, "visibility": "list", "supported_in_api": true, "available_in_plans": ["plus"]],
]]
try JSONSerialization.data(withJSONObject: noAlternateCatalog).write(to: noAlternateCatalogURL)
let noAlternateConfig = """
model = "gpt-6.2-sol"
openai_base_url = "http://127.0.0.1:3425"
model_catalog_json = "\(noAlternateCatalogURL.path)"
"""
try Data(noAlternateConfig.utf8).write(to: noAlternateHome.appendingPathComponent("config.toml"))

let requestLog = root.appendingPathComponent("probe.log")
let loginLog = root.appendingPathComponent("login.log")
let endpointLog = root.appendingPathComponent("endpoint.log")
let authLog = root.appendingPathComponent("auth.log")
let childPIDLog = root.appendingPathComponent("child.pid")
let modeURL = root.appendingPathComponent("fake-mode")
try Data("success\n".utf8).write(to: modeURL)
let fakeCodex = root.appendingPathComponent("fake-codex")
let fakeScript = """
#!/bin/sh
mode=$(/bin/cat '\(modeURL.path)')
if [ "$1" = "login" ]; then
  case "$CODEX_HOME" in */GoodBar-Codex-Probe/*/home) ;; *) echo 'login preflight must use an isolated home' >&2; exit 92 ;; esac
  if [ -e "$CODEX_HOME/auth.json" ]; then
    [ -L "$CODEX_HOME/auth.json" ] && { echo 'preflight auth must not be a symlink' >&2; exit 88; }
    [ "$(/usr/bin/stat -f '%Lp' "$CODEX_HOME/auth.json")" = "400" ] || { echo 'preflight auth must be read-only' >&2; exit 88; }
  fi
  case "$mode" in
    login-required) echo 'Not logged in: SECRET_TOKEN_SHOULD_NOT_APPEAR'; exit 3 ;;
    preflight-fail) echo 'safe preflight failure'; exit 23 ;;
  esac
  printf 'login\\n' >> '\(loginLog.path)'
  echo 'Logged in using ChatGPT'
  exit 0
fi
model=""
cwd=""
sessionID=""
prompt=""
commandResume=no
approval=no
approvalValue=""
approvalConfig=no
sandboxConfig=no
sawExec=no
ignore=no
ignoreRules=no
noMemories=no
json=no
subagents=yes
sandbox=""
effort=""
skip=no
provider=no
providerName=no
providerBase=""
providerWire=no
providerAuth=no
requestRetries=no
streamRetries=no
websockets=yes
catalog=no
while [ "$#" -gt 0 ]; do
  case "$1" in
    --ask-for-approval) shift; approval=yes; approvalValue="$1" ;;
    exec) sawExec=yes ;;
    resume) commandResume=yes ;;
    --ignore-user-config) ignore=yes ;;
    --ignore-rules) ignoreRules=yes ;;
    --no-read-memories) noMemories=yes ;;
    --json) json=yes ;;
    --no-subagents) subagents=no ;;
    --skip-git-repo-check) skip=yes ;;
    --sandbox) shift; sandbox="$1" ;;
    --effort) shift; effort="$1" ;;
    --model) shift; model="$1" ;;
    -C) shift; cwd="$1" ;;
    -c)
      shift
      case "$1" in
        'model_provider="goodbar_probe"') provider=yes ;;
        'model_providers.goodbar_probe.name="goodbar_probe"') providerName=yes ;;
        'model_providers.goodbar_probe.base_url="http://127.0.0.1:3425"') providerBase=configured ;;
        'model_providers.goodbar_probe.base_url="https://api.openai.com/v1"') providerBase=standard ;;
        'model_providers.goodbar_probe.base_url="https://chatgpt.com/backend-api/codex"') providerBase=chatgpt ;;
        'model_providers.goodbar_probe.wire_api="responses"') providerWire=yes ;;
        'model_providers.goodbar_probe.requires_openai_auth=true') providerAuth=yes ;;
        'model_providers.goodbar_probe.request_max_retries=0') requestRetries=yes ;;
        'model_providers.goodbar_probe.stream_max_retries=0') streamRetries=yes ;;
        'model_providers.goodbar_probe.supports_websockets=false') websockets=no ;;
        'approval_policy="never"') approvalConfig=yes ;;
        'sandbox_mode="read-only"') sandboxConfig=yes ;;
        model_catalog_json=*) catalog=yes ;;
        *) echo "unexpected config $1" >&2; exit 97 ;;
      esac
      ;;
    --*) echo "unexpected option $1" >&2; exit 97 ;;
    *)
      if [ "$commandResume" = yes ] && [ -z "$sessionID" ]; then
        sessionID="$1"
      else
        prompt="$1"
      fi
      ;;
  esac
  shift
done
for leaked in CODEX_SESSION_ID CODEX_THREAD_ID CODEX_TOOL_CALL_ID MANAGED_AGENT_SESSION_ID MANAGED_AGENT_SPAWN_TOKEN OPENAI_API_KEY GOODBAR_FAKE_MODE; do
  eval "present=\\${$leaked+x}"
  [ "$present" = x ] && { echo "inherited $leaked" >&2; exit 90; }
done
[ "$HOME" = '\(probeHome.path)' ] || { echo 'unexpected HOME' >&2; exit 91; }
case "$CODEX_HOME" in
  '\(probeConfig.path)'|'\(explicitCodexHome.path)'|'\(missingPrimaryHome.path)'|'\(hiddenPrimaryHome.path)'|'\(noCatalogHome.path)'|'\(noAlternateHome.path)')
    echo 'model request must not use the personal Codex home' >&2; exit 92 ;;
  */GoodBar-Codex-Probe/*/home) ;;
  *) echo 'unexpected isolated CODEX_HOME' >&2; exit 92 ;;
esac
if [ -e "$CODEX_HOME/auth.json" ]; then
  [ -L "$CODEX_HOME/auth.json" ] && { echo 'auth must not be a symlink' >&2; exit 88; }
  [ -f "$CODEX_HOME/auth.json" ] || { echo 'auth must be a regular file' >&2; exit 88; }
  authPerm=$(/usr/bin/stat -f '%Lp' "$CODEX_HOME/auth.json")
  [ "$authPerm" = "400" ] || { echo "unexpected auth permissions $authPerm" >&2; exit 88; }
  /usr/bin/grep -q 'fixture-credential' "$CODEX_HOME/auth.json" || { echo 'missing fixture auth' >&2; exit 88; }
  if (printf 'tampered' >> "$CODEX_HOME/auth.json") 2>/dev/null; then echo 'auth copy must be read-only' >&2; exit 88; fi
  printf 'present:%s\\n' "$authPerm" >> '\(authLog.path)'
else
  printf 'absent\\n' >> '\(authLog.path)'
fi
[ "$PATH" = '/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/opt/homebrew/bin' ] || { echo 'unexpected PATH' >&2; exit 93; }
[ "$provider|$providerName|$providerBase|$providerWire|$providerAuth|$requestRetries|$streamRetries|$websockets|$catalog" = 'yes|yes|configured|yes|yes|yes|yes|no|yes' ] || [ "$provider|$providerName|$providerBase|$providerWire|$providerAuth|$requestRetries|$streamRetries|$websockets|$catalog" = 'yes|yes|standard|yes|yes|yes|yes|no|yes' ] || [ "$provider|$providerName|$providerBase|$providerWire|$providerAuth|$requestRetries|$streamRetries|$websockets|$catalog" = 'yes|yes|chatgpt|yes|yes|yes|yes|no|yes' ] || { echo 'unexpected provider options' >&2; exit 98; }
if [ "$commandResume" = no ]; then
  [ "$approval|$approvalValue|$approvalConfig|$sandboxConfig|$sawExec|$ignore|$ignoreRules|$noMemories|$json|$subagents|$sandbox|$effort|$skip" = 'yes|never|yes|yes|yes|yes|yes|yes|yes|no|read-only|low|yes' ] || { echo 'unexpected first-turn options' >&2; exit 94; }
else
  [ "$approval|$approvalValue|$approvalConfig|$sandboxConfig|$sawExec|$ignore|$ignoreRules|$noMemories|$json|$subagents|$sandbox|$effort|$skip" = 'yes|never|yes|yes|yes|yes|yes|no|yes|yes||low|yes' ] || { echo 'unexpected resume options' >&2; exit 94; }
fi
if IFS= read -r leakedStdin; then echo 'unexpected stdin data' >&2; exit 96; fi
actual_cwd=$(/bin/pwd -P)
case "$actual_cwd" in */GoodBar-Codex-Probe/*/workspace) ;; *) echo 'unexpected workspace root' >&2; exit 95 ;; esac
[ -z "$(/bin/ls -A "$actual_cwd")" ] || { echo 'unexpected workspace' >&2; exit 95; }
if [ "$commandResume" = no ]; then
  expected_cwd=$(cd "$cwd" 2>/dev/null && /bin/pwd -P)
  [ -n "$cwd" ] && [ "$actual_cwd" = "$expected_cwd" ] || { echo 'unexpected workspace argument' >&2; exit 95; }
fi
printf '%s\\n' "$model" >> '\(requestLog.path)'
printf '%s\\n' "$providerBase" >> '\(endpointLog.path)'
turn=$(/usr/bin/wc -l < '\(requestLog.path)' | /usr/bin/tr -d ' ')
case "$mode" in
  backup-fails) [ "$model" = "gpt-6.3-astra" ] && { echo 'safe backup failure' >&2; exit 18; } ;;
  third-fails)
    [ "$turn" = "3" ] && [ "$model" = "gpt-6.2-sol" ] && { echo 'safe third failure token=SECRET_TOKEN_SHOULD_NOT_APPEAR' >&2; exit 20; }
    ;;
  fail) echo 'safe fake failure token=SECRET_TOKEN_SHOULD_NOT_APPEAR' >&2; exit 17 ;;
  network) echo 'error sending request: connection refused SECRET_TOKEN_SHOULD_NOT_APPEAR' >&2; exit 9 ;;
  quota) echo '429 insufficient_quota SECRET_TOKEN_SHOULD_NOT_APPEAR' >&2; exit 7 ;;
  login) echo 'Not logged in SECRET_TOKEN_SHOULD_NOT_APPEAR' >&2; exit 3 ;;
  signal) kill -KILL $$ ;;
  sleep) exec /bin/sleep 30 ;;
  network-loop)
    echo '{"type":"error","message":"Reconnecting... waiting for network (Connection failed: error sending request)"}'
    exec /bin/sleep 30
    ;;
  child-sleep)
    /bin/sleep 30 &
    child=$!
    printf '%s\\n' "$child" > '\(childPIDLog.path)'
    wait "$child"
    ;;
esac
if [ "$mode" = "missing-completion" ]; then
  echo '{"type":"thread.started","message":"SECRET_TOKEN_SHOULD_NOT_APPEAR"}'
  exit 0
fi
if [ "$commandResume" = no ]; then
  sessionID='11111111-1111-4111-8111-111111111111'
else
  [ "$sessionID" = '11111111-1111-4111-8111-111111111111' ] || { echo 'unexpected session id' >&2; exit 97; }
fi
echo '{"type":"thread.started","thread_id":"11111111-1111-4111-8111-111111111111"}'
sessionDir="$CODEX_HOME/sessions/2026/12"
sessionFile="$sessionDir/rollout-fake-$sessionID.jsonl"
writeSession=yes
emitContext=yes
emitUsage=yes
emitComplete=yes
markerText="$prompt"
greeting=yes
replyModel="$model"
contextModel="$model"
usageModel="$model"
case "$mode" in
  mismatch-context) [ "$turn" = "2" ] && contextModel='wrong-test-model' ;;
  mismatch-usage) [ "$turn" = "2" ] && usageModel='wrong-test-model' ;;
  reply-mismatch) [ "$turn" = "2" ] && replyModel='无法确认' ;;
  missing-greeting) [ "$turn" = "2" ] && greeting=no ;;
  marker-mismatch) [ "$turn" = "2" ] && markerText='unrelated prompt' ;;
  missing-context) [ "$turn" = "2" ] && emitContext=no ;;
  missing-usage) [ "$turn" = "2" ] && emitUsage=no ;;
  missing-complete) [ "$turn" = "2" ] && emitComplete=no ;;
  missing-session) writeSession=no ;;
esac
if [ "$writeSession" = yes ]; then
  if [ "$commandResume" = no ]; then
    /bin/mkdir -p "$sessionDir"
    printf '{"type":"session_meta","payload":{"id":"%s"}}\\n' "$sessionID" > "$sessionFile"
  fi
  [ -f "$sessionFile" ] || { echo 'missing session file' >&2; exit 97; }
  printf '{"type":"event_msg","payload":{"type":"task_started","turn_id":"turn-%s"}}\\n' "$turn" >> "$sessionFile"
  if [ "$emitContext" = yes ]; then
    printf '{"type":"turn_context","payload":{"turn_id":"turn-%s","model":"%s"}}\\n' "$turn" "$contextModel" >> "$sessionFile"
  fi
  printf '{"type":"event_msg","payload":{"type":"item_completed","turn_id":"turn-%s","item":{"type":"UserMessage","content":[{"type":"text","text":"%s"}]}}}\\n' "$turn" "$markerText" >> "$sessionFile"
  if [ "$emitUsage" = yes ]; then
    printf '{"type":"token_usage_record","payload":{"turn_id":"turn-%s","model":"%s"}}\\n' "$turn" "$usageModel" >> "$sessionFile"
  fi
  if [ "$emitComplete" = yes ]; then
    if [ "$greeting" = yes ]; then
      printf '{"type":"event_msg","payload":{"type":"task_complete","turn_id":"turn-%s","last_agent_message":"你好\\\\n使用模型：%s"}}\\n' "$turn" "$replyModel" >> "$sessionFile"
    else
      printf '{"type":"event_msg","payload":{"type":"task_complete","turn_id":"turn-%s","last_agent_message":"使用模型：%s"}}\\n' "$turn" "$replyModel" >> "$sessionFile"
    fi
  fi
fi
echo '{"type":"turn.completed"}'
"""
try Data(fakeScript.utf8).write(to: fakeCodex)
try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeCodex.path)

func requests(_ url: URL) -> [String] {
    ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
}
func resetLogs() throws {
    for url in [requestLog, loginLog, endpointLog, authLog, childPIDLog] { try? FileManager.default.removeItem(at: url) }
}
func probeLeftovers() -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: probeBase.path)) ?? []
}
func fileMode(_ url: URL) -> Int? {
    (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
}
func setMode(_ value: String) throws { try Data((value + "\n").utf8).write(to: modeURL) }
func noLeak(_ result: CodexModelSwitchResult) {
    let all = [result.summary, result.displayMessage, String(describing: result)].joined(separator: " ")
    expect(!all.contains("SECRET_TOKEN_SHOULD_NOT_APPEAR"), "raw CLI output must never reach result or UI")
}
let pollutedEnvironment: [String: String] = [
    "HOME": "/tmp/polluted-home", "USER": "example", "LOGNAME": "example", "LANG": "en_US.UTF-8",
    "PATH": "/opt/example/bin:/usr/local/bin:/usr/bin",
    "CODEX_HOME": root.appendingPathComponent("managed-runtime-home").path,
    "CODEX_SESSION_ID": "nested-session", "CODEX_THREAD_ID": "nested-thread", "CODEX_TOOL_CALL_ID": "nested-call",
    "MANAGED_AGENT_SESSION_ID": "nested-runtime", "MANAGED_AGENT_SPAWN_TOKEN": "secret-runtime-token",
    "OPENAI_API_KEY": "secret-api-key", "GOODBAR_FAKE_MODE": "inherited-mode",
]
let activeProbe = CodexActiveModelProbe(executableURL: fakeCodex, home: probeHome, environment: pollutedEnvironment, temporaryBase: probeBase)
let progressRecorder = ProgressRecorder()
let activeResult = await activeProbe.run { progressRecorder.append($0) }
expect(activeResult.status == .succeeded, "fake CLI should execute primary, alternate, primary: \(activeResult.status.rawValue) \(String(describing: activeResult.diagnostics))")
expect(activeResult.diagnostics?.stage == .completed && activeResult.diagnostics?.requestCount == 3 && activeResult.diagnostics?.exitCode == 0,
       "success diagnostics should report stage, zero exit and exactly three launched requests")
expect(activeResult.diagnostics?.endpointSource == .configured && activeResult.diagnostics?.requestDurationsMs.count == 3
       && (activeResult.diagnostics?.totalDurationMs ?? -1) >= 0,
       "success diagnostics should retain configured endpoint source and redacted durations")
expect(requests(requestLog) == ["gpt-6.2-sol", "gpt-6.3-astra", "gpt-6.2-sol"],
       "fixed primary model, official catalog priority alternate, then fixed primary should be requested")
expect(!activeResult.summary.contains("gpt-6.2-sol") && !activeResult.displayMessage.contains("gpt-6.2-sol")
       && !String(describing: activeResult).contains("gpt-6.2-sol")
       && !String(describing: activeResult).contains("gpt-6.3-astra"),
       "model identifiers must stay absent from results, diagnostics and UI copy")
expect(requests(endpointLog) == ["configured", "configured", "configured"],
       "configured local Codex base URL should be forwarded through the isolated probe provider")
expect(requests(loginLog) == ["login"], "login preflight should use the existing CLI login without counting as a model request")
expect(progressRecorder.snapshot == [
    .preflight, .resolvingModels, .preparingWorkspace,
    .requesting(index: 1, total: 3), .requestCompleted(index: 1, total: 3),
    .requesting(index: 2, total: 3), .requestCompleted(index: 2, total: 3),
    .requesting(index: 3, total: 3), .requestCompleted(index: 3, total: 3),
    .completed,
], "active probe should report fixed, ordered stage progress without identifiers")

expect(activeResult.summary.contains("临时会话记录") && activeResult.summary.contains("本地记录"),
       "success should be attributed to verified temporary-session fields and local evidence only")
expect(requests(authLog) == ["present:400", "present:400", "present:400"],
       "each request should see a private read-only credential copy, not a symlink to the real auth file")
expect(probeLeftovers().isEmpty, "normal completion should remove the temporary probe home and credential copy")
expect((try? Data(contentsOf: realAuthURL)) == realAuthFixture && fileMode(realAuthURL) == 0o600,
       "the real auth.json must remain unchanged and private")

let verificationModes: [(mode: String, status: CodexModelSwitchStatus, reason: CodexProbeFailureReason, display: String)] = [
    ("mismatch-context", .anomaly, .sessionRecordMismatch, "发现模式变化"),
    ("mismatch-usage", .anomaly, .sessionRecordMismatch, "发现模式变化"),
    ("reply-mismatch", .anomaly, .sessionRecordMismatch, "发现模式变化"),
    ("missing-greeting", .anomaly, .sessionRecordMismatch, "发现模式变化"),
    ("marker-mismatch", .anomaly, .sessionRecordMismatch, "发现模式变化"),
    ("missing-context", .unknown, .sessionRecordIncomplete, "无法判断"),
    ("missing-usage", .unknown, .sessionRecordIncomplete, "无法判断"),
    ("missing-complete", .unknown, .sessionRecordIncomplete, "无法判断"),
    ("missing-session", .unknown, .sessionRecordIncomplete, "无法判断"),
]
for item in verificationModes {
    try setMode(item.mode)
    try resetLogs()
    let result = await activeProbe.run()
    noLeak(result)
    expect(result.status == item.status && result.diagnostics?.reason == item.reason
           && result.diagnostics?.stage == .validateResponse && result.diagnostics?.requestCount == 3
           && result.displayMessage == item.display
           && requests(requestLog) == ["gpt-6.2-sol", "gpt-6.3-astra", "gpt-6.2-sol"]
           && !result.summary.contains("gpt-6.2-sol") && !result.summary.contains("gpt-6.3-astra")
           && !String(describing: result).contains("gpt-6.2-sol")
           && !String(describing: result).contains("gpt-6.3-astra"),
           "session verification mode \(item.mode) should report \(item.status.rawValue) with three requests and redacted output; got \(result.status.rawValue) \(String(describing: result.diagnostics))")
}

try setMode("success")
try resetLogs()
let nonNestedEnvironment = ["HOME": "/tmp/polluted-home", "USER": "example", "LANG": "en_US.UTF-8",
    "CODEX_HOME": explicitCodexHome.path, "OPENAI_API_KEY": "secret-api-key"]
let explicitHomeProbe = CodexActiveModelProbe(executableURL: fakeCodex, home: probeHome, environment: nonNestedEnvironment, temporaryBase: probeBase)
let explicitHomeResult = await explicitHomeProbe.run()
expect(explicitHomeResult.status == .succeeded && explicitHomeResult.diagnostics?.requestCount == 3
       && explicitHomeResult.diagnostics?.endpointSource == .standardOpenAI,
       "an explicit non-nested CODEX_HOME should be honored while still using the sanitized child environment")
expect(requests(requestLog) == ["gpt-6.2-sol", "gpt-6.3-astra", "gpt-6.2-sol"],
       "explicit CODEX_HOME should still use the fixed primary and catalog-priority alternate")
expect(requests(endpointLog) == ["standard", "standard", "standard"], "missing base URL should use the explicit standard OpenAI endpoint")

try setMode("success")
try resetLogs()
let missingPrimaryProbe = CodexActiveModelProbe(executableURL: fakeCodex, home: probeHome,
    codexHome: missingPrimaryHome, environment: pollutedEnvironment, temporaryBase: probeBase)
let missingPrimaryResult = await missingPrimaryProbe.run()
expect(missingPrimaryResult.status == .modelUnavailable
       && missingPrimaryResult.diagnostics?.reason == .primaryModelUnavailable
       && missingPrimaryResult.diagnostics?.requestCount == 0
       && missingPrimaryResult.displayMessage == "主模型不在可用目录"
       && missingPrimaryResult.summary.contains("不在当前可用模型目录")
       && requests(requestLog).isEmpty,
       "an available catalog without gpt-6.2-sol should report an explicit redacted primary-unavailable state and make no request")

try resetLogs()
let hiddenPrimaryProbe = CodexActiveModelProbe(executableURL: fakeCodex, home: probeHome,
    codexHome: hiddenPrimaryHome, environment: pollutedEnvironment, temporaryBase: probeBase)
let hiddenPrimaryResult = await hiddenPrimaryProbe.run()
expect(hiddenPrimaryResult.status == .modelUnavailable
       && hiddenPrimaryResult.diagnostics?.reason == .primaryModelUnavailable
       && hiddenPrimaryResult.diagnostics?.requestCount == 0
       && hiddenPrimaryResult.displayMessage == "主模型不在可用目录"
       && requests(requestLog).isEmpty,
       "a hidden or prefix-alias primary entry should not satisfy availability of gpt-6.2-sol")

try resetLogs()
let noCatalogProbe = CodexActiveModelProbe(executableURL: fakeCodex, home: probeHome,
    codexHome: noCatalogHome, environment: pollutedEnvironment, temporaryBase: probeBase)
let noCatalogResult = await noCatalogProbe.run()
expect(noCatalogResult.status == .modelUnavailable
       && noCatalogResult.diagnostics?.reason == .primaryModelUnavailable
       && noCatalogResult.diagnostics?.requestCount == 0
       && noCatalogResult.displayMessage == "主模型不在可用目录"
       && requests(requestLog).isEmpty,
       "a missing catalog should not fall back to the configured default model")

try resetLogs()
let noAlternateProbe = CodexActiveModelProbe(executableURL: fakeCodex, home: probeHome,
    codexHome: noAlternateHome, environment: pollutedEnvironment, temporaryBase: probeBase)
let noAlternateResult = await noAlternateProbe.run()
expect(noAlternateResult.status == .unknown
       && noAlternateResult.diagnostics?.reason == .modelsUnavailable
       && noAlternateResult.diagnostics?.requestCount == 0
       && requests(requestLog).isEmpty,
       "a catalog without a different available alternate should fail before any model request")

// Endpoint hardening: reject plaintext remote, arbitrary HTTPS and allowlist-confusion targets
// before preflight or any request, while loopback HTTP and official OpenAI HTTPS remain usable.
let unsafeEndpointCases: [(name: String, base: String)] = [
    ("plaintext-remote", "http://example.com/v1"),
    ("plaintext-private", "http://192.168.1.20:8080/v1"),
    ("third-party-https", "https://example.com/v1"),
    ("host-suffix", "https://api.openai.com.example.com/v1"),
    ("host-prefix", "https://evil-openai.com/v1"),
    ("userinfo", "https://user:pass@api.openai.com/v1"),
    ("query", "https://api.openai.com/v1?x=1"),
    ("fragment", "https://api.openai.com/v1#fragment"),
    ("unsupported-scheme", "ftp://127.0.0.1:3425"),
]
for item in unsafeEndpointCases {
    let home = root.appendingPathComponent("endpoint-\(item.name)-home")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    let text = """
    model = "gpt-6.2-sol"
    openai_base_url = "\(item.base)"
    model_catalog_json = "\(catalogURL.path)"
    """
    try Data(text.utf8).write(to: home.appendingPathComponent("config.toml"))
    try setMode("success")
    try resetLogs()
    let probe = CodexActiveModelProbe(executableURL: fakeCodex, home: probeHome, codexHome: home,
                                      environment: pollutedEnvironment, temporaryBase: probeBase)
    let result = await probe.run()
    noLeak(result)
    expect(result.status == .executionFailed && result.diagnostics?.reason == .endpointRejected
           && result.diagnostics?.stage == .resolveModels && result.diagnostics?.requestCount == 0
           && result.displayMessage == "目标地址不受支持（仅允许本机或 OpenAI 官方 HTTPS）"
           && requests(requestLog).isEmpty && requests(loginLog).isEmpty
           && requests(endpointLog).isEmpty,
           "unsafe endpoint \(item.name) must be rejected before preflight or model requests")
    expect(probeLeftovers().isEmpty, "rejected endpoint should leave no temporary probe files")
}

for (name, base, expectedSource) in [
    ("official-openai", "https://api.openai.com/v1", "standard"),
    ("official-chatgpt", "https://chatgpt.com/backend-api/codex", "chatgpt"),
] {
    let home = root.appendingPathComponent("endpoint-\(name)-home")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    let text = """
    model = "gpt-6.2-sol"
    openai_base_url = "\(base)"
    model_catalog_json = "\(catalogURL.path)"
    """
    try Data(text.utf8).write(to: home.appendingPathComponent("config.toml"))
    try setMode("success")
    try resetLogs()
    let probe = CodexActiveModelProbe(executableURL: fakeCodex, home: probeHome, codexHome: home,
                                      environment: pollutedEnvironment, temporaryBase: probeBase)
    let result = await probe.run()
    expect(result.status == .succeeded && result.diagnostics?.endpointSource == .configured
           && requests(endpointLog) == [expectedSource, expectedSource, expectedSource],
           "official HTTPS endpoint \(name) should be allowed through the configured provider")
}

// Model IDs with control characters are rejected in catalog metadata and detector input.
expect(CodexModelIdentifier.isValid("gpt-6.2-sol"), "ordinary model IDs should be valid")
expect(!CodexModelIdentifier.isValid("gpt-6.2-sol\u{0007}"), "control characters in model IDs must be rejected")
expect(!CodexModelIdentifier.isValid("gpt-6.2\nsol"), "line breaks in model IDs must be rejected")
expect(!CodexModelIdentifier.isValid(""), "empty model IDs must be rejected")
let unsafeModelInput = CodexModelSwitchInput(codexHome: root, workerID: "worker-fixture", parentID: "parent-fixture",
                                             primaryModel: "model\u{0007}-a", alternateModel: "model-b")
expect(detector.detect(unsafeModelInput).status == .missingInput,
       "detector input with control characters in a model ID should fail closed")

let controlCatalogURL = root.appendingPathComponent("control-catalog.json")
let controlCatalog: [String: Any] = ["models": [
    ["slug": "gpt-6.3-astra\u{0007}", "priority": 0, "visibility": "list", "supported_in_api": true, "available_in_plans": ["plus"]],
    ["slug": "gpt-6.2-sol", "priority": 1, "visibility": "list", "supported_in_api": true, "available_in_plans": ["plus"]],
]]
try JSONSerialization.data(withJSONObject: controlCatalog).write(to: controlCatalogURL)
let controlCatalogHome = root.appendingPathComponent("control-catalog-home")
try FileManager.default.createDirectory(at: controlCatalogHome, withIntermediateDirectories: true)
try Data("""
model = "gpt-6.2-sol"
openai_base_url = "http://127.0.0.1:3425"
model_catalog_json = "\(controlCatalogURL.path)"
""".utf8).write(to: controlCatalogHome.appendingPathComponent("config.toml"))
try setMode("success")
try resetLogs()
let controlCatalogResult = await CodexActiveModelProbe(executableURL: fakeCodex, home: probeHome,
    codexHome: controlCatalogHome, environment: pollutedEnvironment, temporaryBase: probeBase).run()
expect(controlCatalogResult.status == .unknown && controlCatalogResult.diagnostics?.reason == .modelsUnavailable
       && controlCatalogResult.diagnostics?.requestCount == 0 && requests(requestLog).isEmpty,
       "catalog entries with control characters must not become alternate model IDs")

let oversizeCatalogURL = root.appendingPathComponent("oversize-catalog.json")
var oversizeData = try JSONSerialization.data(withJSONObject: catalog)
oversizeData.append(Data(repeating: 0x20, count: 4_194_305))
try oversizeData.write(to: oversizeCatalogURL)
let oversizeCatalogHome = root.appendingPathComponent("oversize-catalog-home")
try FileManager.default.createDirectory(at: oversizeCatalogHome, withIntermediateDirectories: true)
try Data("""
model = "gpt-6.2-sol"
openai_base_url = "http://127.0.0.1:3425"
model_catalog_json = "\(oversizeCatalogURL.path)"
""".utf8).write(to: oversizeCatalogHome.appendingPathComponent("config.toml"))
try setMode("success")
try resetLogs()
let oversizeCatalogResult = await CodexActiveModelProbe(executableURL: fakeCodex, home: probeHome,
    codexHome: oversizeCatalogHome, environment: pollutedEnvironment, temporaryBase: probeBase).run()
expect(oversizeCatalogResult.status == .modelUnavailable
       && oversizeCatalogResult.diagnostics?.reason == .primaryModelUnavailable
       && oversizeCatalogResult.diagnostics?.requestCount == 0 && requests(requestLog).isEmpty,
       "an oversized catalog file must be rejected without selecting models or making requests")

try setMode("preflight-fail")
try resetLogs()
let preflightFailure = await activeProbe.run()
expect(preflightFailure.status == .executionFailed && preflightFailure.diagnostics?.stage == .preflight
       && preflightFailure.diagnostics?.requestCount == 0 && preflightFailure.diagnostics?.exitCode == 23
       && preflightFailure.diagnostics?.reason == .preflightFailed && preflightFailure.displayMessage.contains("23"),
       "login preflight failure should report its stage and exit code without making a model request")
expect(requests(requestLog).isEmpty, "failed preflight should make zero model requests")

try setMode("backup-fails")
try resetLogs()
let backupFailure = await activeProbe.run()
expect(backupFailure.status == .executionFailed && backupFailure.diagnostics?.requestCount == 2
       && backupFailure.diagnostics?.exitCode == 18 && backupFailure.diagnostics?.reason == .nonZeroExit,
       "backup failure should stop after exactly two launched requests and preserve exit code")
expect(requests(requestLog) == ["gpt-6.2-sol", "gpt-6.3-astra"], "no third request follows an alternate-model failure")
expect(backupFailure.displayMessage == "主动探测失败（退出码 18）", "UI should show a concise redacted exit code")

try setMode("third-fails")
try resetLogs()
let thirdFailure = await activeProbe.run()
noLeak(thirdFailure)
expect(thirdFailure.status == .executionFailed && thirdFailure.diagnostics?.exitCode == 20
       && thirdFailure.diagnostics?.requestCount == 3 && thirdFailure.diagnostics?.reason == .primaryModelFailed
       && thirdFailure.displayMessage == "主模型不可用（退出码 20）",
       "failure on the repeated primary request should preserve the third-request sequence and report a redacted primary state")
expect(requests(requestLog) == ["gpt-6.2-sol", "gpt-6.3-astra", "gpt-6.2-sol"],
       "the third request should be the fixed primary model again")

try setMode("login-required")
try resetLogs()
let loginProbeResult = await activeProbe.run()
noLeak(loginProbeResult)
expect(loginProbeResult.status == .notLoggedIn && loginProbeResult.displayMessage == "需要先登录 Codex",
       "CLI login failure should have a dedicated user status")
expect(loginProbeResult.diagnostics?.stage == .preflight && loginProbeResult.diagnostics?.requestCount == 0
       && loginProbeResult.diagnostics?.exitCode == 3 && loginProbeResult.diagnostics?.reason == .loginRequired,
       "failed login preflight should make zero model requests and retain only safe code")
expect(requests(requestLog).isEmpty, "not-logged-in preflight should not execute any model request")

try setMode("fail")
try resetLogs()
let failedProbe = await activeProbe.run()
noLeak(failedProbe)
expect(failedProbe.status == .executionFailed && failedProbe.diagnostics?.exitCode == 17
       && failedProbe.diagnostics?.requestCount == 1 && failedProbe.diagnostics?.reason == .primaryModelFailed
       && failedProbe.summary.contains("17") && failedProbe.displayMessage == "主模型不可用（退出码 17）"
       && requests(requestLog) == ["gpt-6.2-sol"],
       "a failed primary request should stop immediately with a redacted primary-unavailable state and no alternate fallback")

try setMode("network")
try resetLogs()
let networkProbe = await activeProbe.run()
noLeak(networkProbe)
expect(networkProbe.status == .networkFailed && networkProbe.displayMessage == "无法连接 Codex"
       && networkProbe.diagnostics?.exitCode == 9 && networkProbe.diagnostics?.requestCount == 1,
       "network errors should be classified without exposing response text")

try setMode("network-loop")
try resetLogs()
let networkLoopProbe = CodexActiveModelProbe(executableURL: fakeCodex, home: probeHome,
    limits: .init(total: 8, perRequest: 6, preflight: 2), environment: pollutedEnvironment, temporaryBase: probeBase)
let networkLoopResult = await networkLoopProbe.run()
noLeak(networkLoopResult)
expect(networkLoopResult.status == .networkFailed && networkLoopResult.diagnostics?.reason == .networkError
       && networkLoopResult.diagnostics?.requestCount == 1
       && networkLoopResult.diagnostics?.terminationSignal != nil
       && (networkLoopResult.diagnostics?.totalDurationMs ?? 9_999) < 5_000,
       "CLI reconnect loops should be stopped as a network failure instead of waiting for the full timeout")

try setMode("quota")
try resetLogs()
let quotaProbe = await activeProbe.run()
noLeak(quotaProbe)
expect(quotaProbe.status == .quotaInsufficient && quotaProbe.diagnostics?.exitCode == 7
       && quotaProbe.diagnostics?.reason == .quotaLimited && quotaProbe.diagnostics?.requestCount == 1,
       "quota errors should be classified without exposing response text")

try setMode("missing-completion")
try resetLogs()
let incompleteProbe = await activeProbe.run()
noLeak(incompleteProbe)
expect(incompleteProbe.status == .executionFailed && incompleteProbe.diagnostics?.exitCode == 0
       && incompleteProbe.diagnostics?.reason == .missingCompletion && incompleteProbe.displayMessage.contains("0"),
       "exit zero without turn.completed should not count as success")

try setMode("signal")
try resetLogs()
let signaledProbe = await activeProbe.run()
expect(signaledProbe.status == .executionFailed && signaledProbe.diagnostics?.exitCode == nil
       && signaledProbe.diagnostics?.terminationSignal == 9 && signaledProbe.diagnostics?.requestCount == 1
       && signaledProbe.displayMessage.contains("信号 9"),
       "signal termination should report the signal instead of a fake exit code")

try setMode("child-sleep")
try resetLogs()
let shortProbe = CodexActiveModelProbe(executableURL: fakeCodex, home: probeHome,
    limits: .init(total: 1.5, perRequest: 0.4, preflight: 1), environment: pollutedEnvironment, temporaryBase: probeBase)
let timeoutProbeResult = await shortProbe.run()
expect(timeoutProbeResult.status == .timedOut && timeoutProbeResult.diagnostics?.reason == .timedOut
       && timeoutProbeResult.diagnostics?.requestCount == 1 && timeoutProbeResult.diagnostics?.exitCode == nil
       && timeoutProbeResult.diagnostics?.terminationSignal != nil
       && timeoutProbeResult.diagnostics?.requestDurationsMs.count == 1
       && (timeoutProbeResult.diagnostics?.totalDurationMs ?? 0) >= 350,
       "slow CLI should be terminated at the per-request deadline with signal and timing diagnostics")
let childPID = pid_t((try? String(contentsOf: childPIDLog, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)).flatMap(Int32.init) ?? -1)
expect(childPID > 0, "slow CLI fixture should launch a descendant in the same process group")
for _ in 0..<100 where processExists(childPID) { try await Task.sleep(for: .milliseconds(20)) }
expect(!processExists(childPID), "timeout should terminate the entire child process group")
expect(probeLeftovers().isEmpty, "timeout should remove the temporary probe home, session files and credential copy")

try setMode("sleep")
try resetLogs()
let cancelProbe = CodexActiveModelProbe(executableURL: fakeCodex, home: probeHome,
    limits: .init(total: 12, perRequest: 6, preflight: 2), environment: pollutedEnvironment, temporaryBase: probeBase)
let cancelTask = Task { await cancelProbe.run() }
for _ in 0..<100 where requests(requestLog).isEmpty { try await Task.sleep(for: .milliseconds(20)) }
expect(requests(requestLog).count == 1, "cancel test should wait until the fake CLI has started")
cancelTask.cancel()
let cancelProbeResult = await cancelTask.value
expect(cancelProbeResult.status == .cancelled && cancelProbeResult.diagnostics?.reason == .cancelled
       && cancelProbeResult.diagnostics?.requestCount == 1
       && cancelProbeResult.diagnostics?.terminationSignal != nil
       && cancelProbeResult.diagnostics?.requestDurationsMs.count == 1,
       "cancel should terminate the active process group and report request count, signal and timing")
expect(probeLeftovers().isEmpty, "cancellation should remove the temporary probe home, session files and credential copy")

let missingExecutable = root.appendingPathComponent("missing-codex")
let missingProbe = CodexActiveModelProbe(executableURL: missingExecutable, home: probeHome, environment: pollutedEnvironment, temporaryBase: probeBase)
let missingResult = await missingProbe.run()
expect(missingResult.status == .executionFailed && missingResult.diagnostics?.launchFailure == .executableNotFound
       && missingResult.diagnostics?.requestCount == 0 && missingResult.diagnostics?.exitCode == nil
       && missingResult.displayMessage.contains("未找到可执行文件"),
       "missing executable should report a launch failure category with no request")

let nonExecutable = root.appendingPathComponent("non-executable-codex")
try Data("not executable".utf8).write(to: nonExecutable)
let nonExecutableProbe = CodexActiveModelProbe(executableURL: nonExecutable, home: probeHome, environment: pollutedEnvironment, temporaryBase: probeBase)
let nonExecutableResult = await nonExecutableProbe.run()
expect(nonExecutableResult.status == .executionFailed && nonExecutableResult.diagnostics?.launchFailure == .notExecutable
       && nonExecutableResult.diagnostics?.requestCount == 0 && nonExecutableResult.displayMessage.contains("没有执行权限"),
       "non-executable CLI should report a permission category without launching it")

let invalidExecutable = root.appendingPathComponent("invalid-interpreter-codex")
try Data("#!/definitely/missing/interpreter\nexit 0\n".utf8).write(to: invalidExecutable)
try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: invalidExecutable.path)
let invalidProbe = CodexActiveModelProbe(executableURL: invalidExecutable, home: probeHome, environment: pollutedEnvironment, temporaryBase: probeBase)
let invalidResult = await invalidProbe.run()
expect(invalidResult.status == .executionFailed && invalidResult.diagnostics?.launchFailure != CodexProbeLaunchFailure.none
       && invalidResult.diagnostics?.launchFailure != CodexProbeLaunchFailure.executableNotFound && invalidResult.diagnostics?.requestCount == 0
       && invalidResult.diagnostics?.launchErrorCode != nil
       && invalidResult.diagnostics?.exitCode == nil && invalidResult.displayMessage.contains("无法启动 Codex"),
       "an invalid interpreter should report the actual spawn failure category and errno")

try setMode("success")
try resetLogs()
let beforeDedupe = requests(requestLog)
let dedupeGate = CodexModelSwitchRunGate()
var activeGate = dedupeGate
expect(activeGate.begin() && !activeGate.begin(), "continuous clicks should not start parallel probes")
let afterDedupe = requests(requestLog)
expect(beforeDedupe == afterDedupe, "click deduplication gate should not invoke Codex")

// Startup cleanup: dead-process leftovers containing a credential copy and session
// files are removed, while a live sibling probe is preserved until it is stale.
expect(probeLeftovers().isEmpty, "all probe runs should leave no temporary directories behind")
expect((try? Data(contentsOf: realAuthURL)) == realAuthFixture && fileMode(realAuthURL) == 0o600,
       "no probe path should modify the real auth.json or its permissions")
let cleanupBase = root.appendingPathComponent("cleanup-base")
try FileManager.default.createDirectory(at: cleanupBase, withIntermediateDirectories: true)
let deadRun = cleanupBase.appendingPathComponent("run-999999-\(UUID().uuidString)", isDirectory: true)
let liveRun = cleanupBase.appendingPathComponent("run-\(getpid())-\(UUID().uuidString)", isDirectory: true)
for run in [deadRun, liveRun] {
    let home = run.appendingPathComponent("home", isDirectory: true)
    let sessions = home.appendingPathComponent("sessions/2026/12", isDirectory: true)
    try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let auth = home.appendingPathComponent("auth.json")
    try Data("fixture-credential".utf8).write(to: auth)
    try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: auth.path)
    try Data("{}\n".utf8).write(to: sessions.appendingPathComponent("rollout-stale.jsonl"))
    try FileManager.default.createDirectory(at: run.appendingPathComponent("workspace", isDirectory: true),
                                            withIntermediateDirectories: true, attributes: nil)
}
CodexActiveModelProbe.cleanupStaleArtifacts(in: cleanupBase)
expect(!FileManager.default.fileExists(atPath: deadRun.path),
       "startup cleanup should remove credential copies and sessions left by a dead process")
expect(FileManager.default.fileExists(atPath: liveRun.path),
       "startup cleanup should preserve a fresh probe owned by a live process")
CodexActiveModelProbe.cleanupStaleArtifacts(in: cleanupBase, now: Date().addingTimeInterval(3_600))
expect(!FileManager.default.fileExists(atPath: liveRun.path),
       "cleanup should remove aged leftovers even when the recorded PID was reused")
print("codex model switch synthetic checks passed")

    }
}
