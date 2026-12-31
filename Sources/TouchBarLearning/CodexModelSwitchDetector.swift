import Foundation
import OSLog

struct CodexModelSwitchDetector: Sendable {
    typealias Clock = @Sendable () -> Date
    private static let maxTailBytes = 1_048_576
    private static let logger = Logger(subsystem: "io.github.yihuirui.goodbar", category: "CodexModelSwitch")
    private let clock: Clock

    init(clock: @escaping Clock = { Date() }) { self.clock = clock }

    func detect(_ input: CodexModelSwitchInput, timeout: TimeInterval = 8) -> CodexModelSwitchResult {
        guard !input.workerID.isEmpty, !input.parentID.isEmpty,
              CodexModelIdentifier.isValid(input.primaryModel),
              CodexModelIdentifier.isValid(input.alternateModel),
              input.primaryModel.caseInsensitiveCompare(input.alternateModel) != .orderedSame else {
            let result = failure(.missingInput, sourcePath: nil)
            Self.logger.info("stage=call_detector code=missing_input count=0")
            Self.logger.info("stage=summarize_result code=\(result.status.rawValue, privacy: .public) count=0")
            return result
        }
        let started = clock()
        guard input.codexHome.path.hasPrefix("/") else {
            let result = failure(.notLoggedIn, sourcePath: nil)
            Self.logger.info("stage=parse_codex_home code=invalid_root count=0")
            Self.logger.info("stage=summarize_result code=\(result.status.rawValue, privacy: .public) count=0")
            return result
        }
        do {
            guard let path = try locate(home: input.codexHome, workerID: input.workerID) else {
                let result = failure(.notLoggedIn, sourcePath: nil)
                Self.logger.info("stage=filter_sessions code=worker_session_not_found count=0")
                Self.logger.info("stage=summarize_result code=\(result.status.rawValue, privacy: .public) count=0")
                return result
            }
            Self.logger.info("stage=call_detector code=started count=1")
            Self.logger.info("stage=read_parse_jsonl code=started count=1")
            let rounds = try parse(path: path, workerID: input.workerID, parentID: input.parentID,
                                   primary: input.primaryModel, alternate: input.alternateModel,
                                   started: started, timeout: timeout)
            if rounds.isEmpty { return failure(.unknown, sourcePath: path.path) }
            let expected = [input.primaryModel, input.alternateModel, input.primaryModel]
            guard rounds.count == expected.count else {
                let status: CodexModelSwitchStatus = rounds.count < expected.count ? .unknown : .anomaly
                return CodexModelSwitchResult(status: status,
                    summary: status.message, rounds: rounds,
                    checkedFields: fields, sourcePath: path.path)
            }
            let passed = zip(rounds, expected).allSatisfy { round, model in
                round.expectedModel == model && round.complete && round.hasDelegationMarker
                    && round.contextModel == model && round.usageModel == model
                    && round.signatureModel == model
            }
            let status: CodexModelSwitchStatus = passed ? .succeeded : .anomaly
            let result = CodexModelSwitchResult(status: status, summary: status.message,
                                                rounds: rounds, checkedFields: fields, sourcePath: path.path)
            Self.logger.info("stage=summarize_result code=\(status.rawValue, privacy: .public) count=\(rounds.count, privacy: .public)")
            return result
        } catch let error as DetectorError {
            let status: CodexModelSwitchStatus
            switch error {
            case .timedOut: status = .timedOut
            case .ruleChanged: status = .upstreamChanged
            case .malformed: status = .parseFailed
            case .readFailed: status = .readFailed
            }
            Self.logger.info("stage=read_parse_jsonl code=\(status.rawValue, privacy: .public) exception=DetectorError count=0")
            let result = failure(status, sourcePath: error.path)
            Self.logger.info("stage=summarize_result code=\(status.rawValue, privacy: .public) count=0")
            return result
        } catch {
            Self.logger.info("stage=read_parse_jsonl code=parse_failed exception=\(String(reflecting: type(of: error)), privacy: .public) count=0")
            let result = failure(.parseFailed, sourcePath: nil)
            Self.logger.info("stage=summarize_result code=\(result.status.rawValue, privacy: .public) count=0")
            return result
        }
    }

    /// Selects the newest local session that contains enough model and delegation
    /// metadata to evaluate the three-turn pattern. No session or account IDs are
    /// surfaced to the caller.
    func detectLatest(home: URL? = nil, timeout: TimeInterval = 8) -> CodexModelSwitchResult {
        if let home {
            Self.logger.info("stage=resolve_codex_home code=explicit_root count=1")
            return detectLatest(roots: [home], timeout: timeout)
        }
        let fallback = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".codex")
        let configured = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
        var roots: [URL] = []
        for root in [configured, Optional(fallback)].compactMap({ $0 }) {
            if !roots.contains(where: { $0.standardizedFileURL == root.standardizedFileURL }) { roots.append(root) }
        }
        Self.logger.info("stage=resolve_codex_home code=roots_ready count=\(roots.count, privacy: .public)")
        return detectLatest(roots: roots, timeout: timeout)
    }

    func detectLatest(roots: [URL], timeout: TimeInterval = 8) -> CodexModelSwitchResult {
        let started = clock()
        let fm = FileManager.default
        var candidates: [(path: URL, modifiedAt: Date, home: URL)] = []
        for home in roots {
          for folder in ["sessions", "archived_sessions"] {
            let root = home.appendingPathComponent(folder)
            guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]) else { continue }
            for case let path as URL in enumerator where path.pathExtension == "jsonl" {
                let values = try? path.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
                guard values?.isRegularFile == true else { continue }
                candidates.append((path, values?.contentModificationDate ?? .distantPast, home))
            }
          }
        }
        Self.logger.info("stage=enumerate_sessions code=complete count=\(candidates.count, privacy: .public)")
        guard !candidates.isEmpty else {
            Self.logger.info("stage=filter_sessions code=no_session_files count=0")
            Self.logger.info("stage=read_parse_jsonl code=no_input count=0")
            Self.logger.info("stage=select_models code=no_candidates count=0")
            let result = failure(.notLoggedIn, sourcePath: nil)
            Self.logger.info("stage=summarize_result code=\(result.status.rawValue, privacy: .public) count=0")
            return result
        }
        var sawReadFailure = false
        var sawReadableCandidate = false
        var parsedEvents = 0
        var eligibleCandidates = 0
        for candidate in candidates.sorted(by: { $0.modifiedAt > $1.modifiedAt }) {
            let path = candidate.path
            if clock().timeIntervalSince(started) > timeout {
                Self.logger.info("stage=read_parse_jsonl code=timed_out count=\(parsedEvents, privacy: .public)")
                let result = failure(.timedOut, sourcePath: nil)
                Self.logger.info("stage=summarize_result code=\(result.status.rawValue, privacy: .public) count=0")
                return result
            }
            let head: Data
            let bytes: Data
            do {
                head = try readHead(path: path, limit: 65_536)
                bytes = try readTail(path: path, limit: Self.maxTailBytes)
            }
            catch {
                sawReadFailure = true
                Self.logger.info("stage=read_parse_jsonl code=read_error exception=\(String(reflecting: type(of: error)), privacy: .public) count=1")
                continue
            }
            var workerID: String?
            for line in head.split(separator: UInt8(ascii: "\n")) {
                guard let data = String(data: Data(line), encoding: .utf8)?.data(using: .utf8),
                      let event = try? JSONDecoder().decode(Event.self, from: data),
                      event.type == "session_meta" else { continue }
                workerID = event.payload?["id"]?.string
                break
            }
            guard let content = String(data: bytes, encoding: .utf8) else {
                sawReadFailure = true
                Self.logger.info("stage=read_parse_jsonl code=invalid_utf8 count=1")
                continue
            }
            sawReadableCandidate = true
            var parentID: String?
            var turns: [(id: String, model: String?, delegated: Bool, complete: Bool)] = []
            for line in content.split(separator: "\n") {
                if clock().timeIntervalSince(started) > timeout {
                    Self.logger.info("stage=read_parse_jsonl code=timed_out count=\(parsedEvents, privacy: .public)")
                    let result = failure(.timedOut, sourcePath: nil)
                    Self.logger.info("stage=summarize_result code=\(result.status.rawValue, privacy: .public) count=0")
                    return result
                }
                guard let data = String(line).data(using: .utf8), let event = try? JSONDecoder().decode(Event.self, from: data) else { continue }
                parsedEvents += 1
                let payload = event.payload ?? [:]
                if event.type == "event_msg", payload["type"]?.string == "task_started", let id = payload["turn_id"]?.string {
                    if turns.count < 3 { turns.append((id, nil, false, false)) }
                }
                guard let id = payload["turn_id"]?.string, let index = turns.firstIndex(where: { $0.id == id }) else { continue }
                if event.type == "turn_context" { turns[index].model = payload["model"]?.string }
                if event.type == "event_msg", payload["type"]?.string == "item_completed",
                   let output = payload["item"]?.object?["output"]?.string,
                   let range = output.range(of: #"<source_thread_id>([^<]+)</source_thread_id>"#, options: .regularExpression) {
                    let tag = String(output[range])
                    parentID = tag.replacingOccurrences(of: "<source_thread_id>", with: "").replacingOccurrences(of: "</source_thread_id>", with: "")
                    turns[index].delegated = true
                }
                if event.type == "event_msg", payload["type"]?.string == "task_complete" { turns[index].complete = true }
            }
            guard let workerID, let parentID, turns.count == 3,
                  let primary = turns[0].model, let alternate = turns[1].model,
                  primary.caseInsensitiveCompare(alternate) != .orderedSame,
                  turns.allSatisfy({ $0.model != nil && $0.delegated }) else { continue }
            eligibleCandidates += 1
            Self.logger.info("stage=select_models code=eligible_three_turn_pattern count=\(eligibleCandidates, privacy: .public)")
            let input = CodexModelSwitchInput(codexHome: candidate.home, workerID: workerID, parentID: parentID,
                                               primaryModel: primary, alternateModel: alternate)
            Self.logger.info("stage=call_detector code=started count=1")
            let result = detect(input, timeout: max(0.001, timeout - clock().timeIntervalSince(started)))
            Self.logger.info("stage=summarize_result code=\(result.status.rawValue, privacy: .public) count=\(result.rounds.count, privacy: .public)")
            return result
        }
        Self.logger.info("stage=read_parse_jsonl code=completed count=\(parsedEvents, privacy: .public)")
        Self.logger.info("stage=filter_sessions code=\(sawReadFailure && !sawReadableCandidate ? "read_error" : "no_usable_pattern", privacy: .public) count=\(candidates.count, privacy: .public)")
        Self.logger.info("stage=select_models code=no_eligible_candidate count=0")
        let result = failure(sawReadFailure && !sawReadableCandidate ? .readFailed : .unsupportedFormat, sourcePath: nil)
        Self.logger.info("stage=summarize_result code=\(result.status.rawValue, privacy: .public) count=0")
        return result
    }

    /// Executes a local check without retaining a partial result.  This wrapper
    /// gives the UI explicit cancellation and timeout states.
    func run(_ input: CodexModelSwitchInput, timeout: Duration = .seconds(8)) async -> CodexModelSwitchResult {
        if Task.isCancelled { return failure(.cancelled, sourcePath: nil) }
        let result = await withTaskGroup(of: CodexModelSwitchResult.self) { group -> CodexModelSwitchResult in
            let seconds = max(0.001, Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1_000_000_000_000_000_000)
            group.addTask { self.detect(input, timeout: seconds) }
            group.addTask {
                do { try await Task.sleep(for: timeout) }
                catch { return self.failure(.cancelled, sourcePath: nil) }
                return self.failure(.timedOut, sourcePath: nil)
            }
            let value = await group.next() ?? self.failure(.unknown, sourcePath: nil)
            group.cancelAll()
            return value
        }
        return Task.isCancelled ? failure(.cancelled, sourcePath: nil) : result
    }

    private let fields = ["task_started", "turn_context.model", "token_usage_record.model",
                          "delegation 来源和问候标记", "task_complete.last_agent_message"]

    private enum DetectorError: Error {
        case timedOut(path: String?), ruleChanged(path: String?), malformed(path: String?), readFailed(path: String?)
        var path: String? {
            switch self { case .timedOut(let path), .ruleChanged(let path), .malformed(let path), .readFailed(let path): return path }
        }
    }

    private struct Event: Decodable {
        let type: String
        let payload: [String: JSONValue]?
    }

    private enum JSONValue: Decodable {
        case string(String), object([String: JSONValue]), array([JSONValue]), number(Double), bool(Bool), null
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if c.decodeNil() { self = .null }
            else if let value = try? c.decode(String.self) { self = .string(value) }
            else if let value = try? c.decode([String: JSONValue].self) { self = .object(value) }
            else if let value = try? c.decode([JSONValue].self) { self = .array(value) }
            else if let value = try? c.decode(Double.self) { self = .number(value) }
            else if let value = try? c.decode(Bool.self) { self = .bool(value) }
            else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "unsupported JSON") }
        }
        var string: String? { if case .string(let value) = self { return value }; return nil }
        var object: [String: JSONValue]? { if case .object(let value) = self { return value }; return nil }
    }

    private func locate(home: URL, workerID: String) throws -> URL? {
        let fm = FileManager.default
        for folder in ["sessions", "archived_sessions"] {
            let root = home.appendingPathComponent(folder)
            guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { continue }
            for case let path as URL in enumerator where path.pathExtension == "jsonl" && path.lastPathComponent.hasSuffix("-\(workerID).jsonl") {
                return path
            }
        }
        return nil
    }

    private func parse(path: URL, workerID: String, parentID: String, primary: String, alternate: String,
                       started: Date, timeout: TimeInterval) throws -> [CodexModelSwitchRound] {
        let data: Data
        do { data = try readTail(path: path, limit: Self.maxTailBytes) }
        catch { throw DetectorError.readFailed(path: path.path) }
        var rounds: [CodexModelSwitchRound] = []
        var current: (id: String, expected: String, context: String?, usage: String?, marker: Bool, signature: String?, complete: Bool)?
        let expected = [primary, alternate, primary]
        for raw in data.split(separator: 10, omittingEmptySubsequences: true) {
            if clock().timeIntervalSince(started) > timeout { throw DetectorError.timedOut(path: path.path) }
            guard let line = String(data: raw, encoding: .utf8),
                  let lineData = line.data(using: .utf8),
                  let event = try? JSONDecoder().decode(Event.self, from: lineData) else {
                // A writer may leave a final partial line while appending. Ignore
                // only that last line; malformed complete records are unsafe.
                if raw == data.split(separator: 10, omittingEmptySubsequences: true).last { continue }
                throw DetectorError.malformed(path: path.path)
            }
            let payload = event.payload ?? [:]
            if event.type == "session_meta" {
                guard payload["id"]?.string == workerID else { throw DetectorError.ruleChanged(path: path.path) }
                continue
            }
            let type = payload["type"]?.string
            if event.type == "event_msg", type == "task_started" {
                if let current { rounds.append(makeRound(current)) }
                guard let turn = payload["turn_id"]?.string else { throw DetectorError.ruleChanged(path: path.path) }
                guard rounds.count < expected.count else { continue }
                current = (turn, expected[rounds.count], nil, nil, false, nil, false)
            }
            guard let active = current else { continue }
            guard payload["turn_id"]?.string == active.id else { continue }
            if event.type == "turn_context" {
                current?.context = payload["model"]?.string
            } else if event.type == "token_usage_record" {
                current?.usage = payload["model"]?.string
            } else if event.type == "event_msg", type == "item_completed" {
                let item = payload["item"]?.object
                let output = item?["output"]?.string ?? ""
                let marker = output.contains("<source_thread_id>\(parentID)</source_thread_id>")
                    && output.contains("【独立工作会话｜问候 \(rounds.count + 1)/3】")
                current?.marker = marker
            } else if event.type == "event_msg", type == "task_complete" {
                current?.complete = true
                let reply = payload["last_agent_message"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if let range = reply.range(of: "使用模型：") {
                    let suffix = reply[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                    current?.signature = suffix.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                rounds.append(makeRound(current!)); current = nil
            }
        }
        if let current { rounds.append(makeRound(current)) }
        return rounds
    }

    private func readTail(path: URL, limit: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: path)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        let start = size > UInt64(limit) ? size - UInt64(limit) : 0
        try handle.seek(toOffset: start)
        var data = try handle.readToEnd() ?? Data()
        if start > 0, let newline = data.firstIndex(of: 10) {
            data = Data(data[data.index(after: newline)...])
        }
        return data
    }

    private func readHead(path: URL, limit: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: path)
        defer { try? handle.close() }
        return try handle.read(upToCount: limit) ?? Data()
    }

    private func makeRound(_ value: (id: String, expected: String, context: String?, usage: String?, marker: Bool, signature: String?, complete: Bool)) -> CodexModelSwitchRound {
        CodexModelSwitchRound(turnID: value.id, expectedModel: value.expected,
                              contextModel: value.context, usageModel: value.usage,
                              hasDelegationMarker: value.marker, signatureModel: value.signature,
                              complete: value.complete)
    }

    private func failure(_ status: CodexModelSwitchStatus, sourcePath: String?) -> CodexModelSwitchResult {
        CodexModelSwitchResult(status: status, summary: status.message, rounds: [], checkedFields: fields, sourcePath: sourcePath)
    }
}
