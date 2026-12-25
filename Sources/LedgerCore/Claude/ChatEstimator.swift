import Foundation

/// Estimates usage by replaying the model calls behind each reply from the transcript.
///
/// Newer chats have a background session with an official total; there the replay only decides how that total spreads over the
/// hours. Its own numbers count only when the user is signed out or an old chat has no background session.
/// The text factors were fitted on Claude Code requests with real usage (within 5%). Thinking is estimated as
/// duration x output speed. Subagents do not appear in a transcript, so their usage is missed.
public enum ChatEstimator {
    static let perCJK = 1.36, perOther = 0.44, perToolCall = 50.0
    /// System prompt, tools and skills of a newer chat measure about 170k tokens (context_usage in the session metadata, December 2026).
    static func basePrompt(_ hub: Bool) -> Double { hub ? 170_000 : 30_000 }
    static let summaryAfterCompaction = 8_000.0
    /// When a chat compacts itself, also from the session metadata (autocompact_state.threshold).
    static func compactAt(_ hub: Bool) -> Double { hub ? 784_000 : 200_000 }
    static let perImage = 1_500.0
    static let perSearchResult = 1_000.0
    static func speed(_ model: String) -> Double { model.contains("opus-5-6") ? 119 : model.contains("haiku") ? 180 : 95 }

    public struct Turn: Sendable { public var id: String; public var ts: Int; public var model: String; public var calls: Int; public var usage: TokenUsage; public var cost: Double }

    static func tokens(_ s: String) -> Double {
        var cjk = 0, other = 0
        for u in s.unicodeScalars { if u.value > 0x2e7f { cjk += 1 } else { other += 1 } }
        return Double(cjk) * perCJK + Double(other) * perOther
    }
    static func tokens(any v: Any?) -> Double {
        switch v {
        case let s as String: return tokens(s)
        case let a as [Any]: return a.reduce(0) { $0 + tokens(any: $1) }
        case let d as [String: Any]:
            if let t = d["type"] as? String, t == "image" { return perImage }
            if let t = d["text"] as? String { return tokens(t) }
            return d.reduce(0) { $0 + tokens($1.key) + 2 + tokens(any: $1.value) }
        case is NSNumber: return 2
        default: return 0
        }
    }

    /// `messages` is either the whole tree from the service, with retried and edited branches, or the current branch from the desktop cache.
    /// `hub`: newer chats run in a cloud agent and write the 1-hour cache; older ones write the 5-minute cache.
    public static func turns(messages: [[String: Any]], model: String, hub: Bool) -> [Turn] {
        let base = basePrompt(hub), limit = compactAt(hub)
        struct State { var context: Double; var cached = 0.0; var last = 0 }
        var state: [String: State] = [:]
        var out: [Turn] = []
        let ttl = hub ? 3_600_000 : 300_000
        var previous = ""
        for m in messages {
            guard let id = m["uuid"] as? String, let ts = JSONLScanner.parseDate(m["created_at"] as? String) else { continue }
            var s = state[(m["parent_message_uuid"] as? String) ?? ""] ?? state[previous] ?? State(context: base)
            defer { state[id] = s; previous = id }
            let blocks = (m["content"] as? [[String: Any]]) ?? []
            if m["compactionDivider"] as? Bool == true { s.context = base + summaryAfterCompaction; s.cached = 0; continue }
            if m["sender"] as? String == "human" {
                s.context += blocks.reduce(0) { $0 + tokens(any: $1["text"]) }
                for a in (m["attachments"] as? [[String: Any]]) ?? [] { s.context += tokens(any: a["extracted_content"]) }
                for f in ((m["files_v2"] as? [[String: Any]]) ?? []) + ((m["files"] as? [[String: Any]]) ?? []) where f["file_kind"] as? String == "image" { s.context += perImage }
                continue
            }
            guard !blocks.isEmpty else { continue }

            // One reply can run for hours. Bucket it by hour so it does not all land on the day it ended
            struct Bucket { var read = 0.0, write = 0.0, out = 0.0, search = 0, calls = 0, ts = 0 }
            var buckets: [Int: Bucket] = [:]
            var clock = blocks.lazy.compactMap { JSONLScanner.parseDate($0["start_timestamp"] as? String) }.first ?? ts
            if s.last > 0, clock - s.last > ttl { s.cached = 0 }
            var callOut = 0.0, open = false
            func add(_ f: (inout Bucket) -> Void) { var b = buckets[clock / 3_600_000] ?? Bucket(ts: clock); f(&b); buckets[clock / 3_600_000] = b }
            func close() {
                guard open else { return }
                add { $0.calls += 1; $0.read += s.cached; $0.write += max(0, s.context - s.cached); $0.out += callOut }
                s.cached = s.context; s.context += callOut; callOut = 0; open = false
                if s.context > limit { s.context = base + summaryAfterCompaction; s.cached = base }
            }
            for b in blocks {
                switch b["type"] as? String {
                case "thinking":
                    defer { open = true }
                    if let a = JSONLScanner.parseDate(b["start_timestamp"] as? String), let z = JSONLScanner.parseDate(b["stop_timestamp"] as? String), z > a {
                        if !open { clock = max(clock, a) }
                        callOut += Double(z - a) / 1000 * speed(model)
                    }
                case "text": open = true; callOut += tokens(any: b["text"])
                case "tool_use": open = true; callOut += tokens(any: b["input"]) + perToolCall
                case "tool_result":
                    close()
                    if (b["name"] as? String)?.contains("web_search") == true {
                        add { $0.search += 1 }; s.context += Double((b["content"] as? [Any])?.count ?? 0) * perSearchResult
                    } else { s.context += tokens(any: b["content"]) }
                default: break
                }
            }
            close()
            s.last = blocks.reversed().lazy.compactMap { JSONLScanner.parseDate($0["stop_timestamp"] as? String) }.first ?? ts
            for (h, b) in buckets.sorted(by: { $0.key < $1.key }) {
                let usage = TokenUsage(output: Int(b.out), cacheRead: Int(b.read), cacheWrite5m: hub ? 0 : Int(b.write), cacheWrite1h: hub ? Int(b.write) : 0, webSearches: b.search)
                out.append(Turn(id: "\(id)#\(h)", ts: b.ts, model: Pricing.normalize(model), calls: b.calls, usage: usage, cost: Pricing.cost(model: model, usage: usage) ?? 0))
            }
        }
        return out
    }
}
