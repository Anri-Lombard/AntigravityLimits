import Foundation

/// Cache only counters, timestamps, model names and quota readings. Never retain the rollout text.
public actor CodexActivityScanner {
    private let roots: [URL]
    private var cache = [URL: FileSamples]()
    public private(set) var fiveMinutes = [Int64: [String: TokenUsage]]()

    private struct FileSamples {
        let modified: Date
        let size: Int
        var events = [Event]()
        var weekly = [QuotaHistoryEntry]()
        var session = [QuotaHistoryEntry]()
        var credits = [CreditReading]()
    }

    private struct Event {
        struct Identity: Hashable {
            let timestamp: Date
            let model: String
            let total: Int64
            let input: Int64
            let output: Int64
        }
        let id: Identity
        let tokens: TokenUsage
    }

    public init() {
        let root = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        roots = ["sessions", "archived_sessions"].map { root.appendingPathComponent($0) }
    }

    init(sessionsURL: URL, archivedURL: URL) { roots = [sessionsURL, archivedURL] }

    public func refresh(now: Date = Date()) -> (usage: UsageCacheSnapshot, history: QuotaHistoryData, credits: [CreditReading]) {
        let cutoff = now.addingTimeInterval(-30 * 86400)
        var usage = UsageCacheSnapshot()
        var history = QuotaHistoryData()
        var seen = Set<Event.Identity>()
        var credits = [CreditReading]()
        var active = Set<URL>()
        var recent = [Int64: [String: TokenUsage]]()
        let fields: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        for root in roots {
            guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(fields),
                                                             options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in files where url.pathExtension == "jsonl" {
                guard let attrs = try? url.resourceValues(forKeys: fields), attrs.isRegularFile == true,
                      attrs.isSymbolicLink != true, let modified = attrs.contentModificationDate,
                      modified >= cutoff, let size = attrs.fileSize else { continue }
                active.insert(url)
                if cache[url]?.modified != modified || cache[url]?.size != size {
                    cache[url] = Self.scan(url: url, cutoff: cutoff, modified: modified, size: size)
                }
                guard let samples = cache[url] else { continue }
                for event in samples.events where event.id.timestamp >= cutoff && event.id.timestamp <= now {
                    guard seen.insert(event.id).inserted else { continue }
                    let time = Int64(event.id.timestamp.timeIntervalSince1970)
                    usage.halfHours[time / 1800, default: [:]][event.id.model, default: TokenUsage()].add(event.tokens)
                    if now.timeIntervalSince(event.id.timestamp) <= 7200 {
                        recent[time / 300, default: [:]][event.id.model, default: TokenUsage()].add(event.tokens)
                    }
                }
                credits += samples.credits.filter { $0.date >= cutoff && $0.date <= now }
                history.weekly += samples.weekly.filter { $0.capturedAt >= cutoff && $0.capturedAt <= now }
                history.session += samples.session.filter { $0.capturedAt >= cutoff && $0.capturedAt <= now }
            }
        }
        cache = cache.filter { active.contains($0.key) }
        fiveMinutes = recent
        history.weekly.sort { $0.capturedAt < $1.capturedAt }
        history.session.sort { $0.capturedAt < $1.capturedAt }
        return (usage, history, credits)
    }

    private static func scan(url: URL, cutoff: Date, modified: Date, size: Int) -> FileSamples? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        var samples = FileSamples(modified: modified, size: size)
        var model = "Codex"
        var previous: Int64?
        var owner: Data?
        struct SessionHeader: Decodable {
            struct Metadata: Decodable {
                let creator_account_id: String?
                let account_scoped: Bool?
            }
            let payload: Metadata
        }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        typealias Dict = [String: Any]
        func consume(_ line: Data) {
            guard let record = try? JSONSerialization.jsonObject(with: line) as? Dict,
                  let payload = record["payload"] as? Dict else { return }
            if record["type"] as? String == "turn_context" {
                model = payload["model"] as? String ?? "Codex"
                return
            }
            guard record["type"] as? String == "event_msg", payload["type"] as? String == "token_count",
                  let raw = record["timestamp"] as? String,
                  let date = parser.date(from: raw) ?? QuotaFormatter.parseISO8601(raw), date >= cutoff else { return }
            if let rates = payload["rate_limits"] as? Dict, (rates["limit_id"] as? String ?? "codex") == "codex" {
                for key in ["primary", "secondary"] {
                    guard let window = rates[key] as? Dict, let minutes = window["window_minutes"] as? Int,
                          let used = window["used_percent"] as? Double else { continue }
                    let reset = (window["resets_at"] as? Double).map(Date.init(timeIntervalSince1970:))
                    let entry = QuotaHistoryEntry(capturedAt: date, resetsAt: reset, usedPercent: used)
                    if minutes == 10080 {
                        samples.weekly.append(entry)
                        if let owner, let reset, case let .balance(value) = CodexCredits.parse(rates["credits"] as? Dict) {
                            let exhausted = ["primary", "secondary"].contains { field in
                                guard let w = rates[field] as? Dict, let used = w["used_percent"] as? Double,
                                      let minutes = w["window_minutes"] as? Int else { return false }
                                return (minutes == 300 || minutes == 10080) && used >= 100
                            }
                            samples.credits.append(CreditReading(date: date, balance: value, reset: reset,
                                                                 plan: rates["plan_type"] as? String, owner: owner,
                                                                 exhausted: exhausted))
                        }
                    }
                    if minutes == 300 { samples.session.append(entry) }
                }
            }
            guard let info = payload["info"] as? Dict, let last = info["last_token_usage"] as? Dict else { return }
            let totals = info["total_token_usage"] as? Dict
            let cumulative = totals?["total_tokens"] as? Int64
            if let cumulative, cumulative == previous { return }
            previous = cumulative
            let input = max(0, last["input_tokens"] as? Int64 ?? 0)
            let cached = min(input, max(0, last["cached_input_tokens"] as? Int64 ?? 0))
            let output = max(0, last["output_tokens"] as? Int64 ?? 0)
            guard input > 0 || output > 0 else { return }
            // Cached input and reasoning are already included in the respective totals.
            let tokens = TokenUsage(inputTokens: input - cached, outputTokens: output, cacheReadTokens: cached, calls: 1)
            let storedModel: String
            if input > PricingConfig.codexLongContextThreshold, PricingConfig.supportsCodexLongContextPricing(model) {
                storedModel = model + PricingConfig.codexLongContextMarker
            } else {
                storedModel = model
            }
            let id = Event.Identity(timestamp: date, model: storedModel, total: cumulative ?? 0, input: input, output: output)
            samples.events.append(Event(id: id, tokens: tokens))
        }
        // Search line headers before decoding. Large text/tool events never enter the JSON parser.
        let token = Data("\"token_count\"".utf8), context = Data("\"turn_context\"".utf8)
        let header = Data("\"session_meta\"".utf8)
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let end = memchr(base.advanced(by: offset), 10, raw.count - offset).map { base.distance(to: $0) } ?? raw.count
                let prefix = offset..<min(end, offset + 180)
                if offset == 0, data.range(of: header, in: prefix) != nil,
                   let meta = try? JSONDecoder().decode(SessionHeader.self, from: data[offset..<end]).payload,
                   meta.account_scoped == true {
                    owner = CreditReading.ownerKey(meta.creator_account_id)
                } else if data.range(of: token, in: prefix) != nil || data.range(of: context, in: prefix) != nil {
                    consume(data[offset..<end])
                }
                offset = end + 1
            }
        }
        return samples
    }
}
