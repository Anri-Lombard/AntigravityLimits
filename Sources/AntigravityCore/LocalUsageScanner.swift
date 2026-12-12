import Foundation
import SQLite3

public struct TokenUsage: Codable, Sendable, Equatable {
    public var inputTokens: Int64
    public var outputTokens: Int64
    public var cacheReadTokens: Int64
    public var cacheWriteTokens: Int64
    public var calls: Int32

    public init(
        inputTokens: Int64 = 0,
        outputTokens: Int64 = 0,
        cacheReadTokens: Int64 = 0,
        cacheWriteTokens: Int64 = 0,
        calls: Int32 = 0
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.calls = calls
    }

    public mutating func add(_ other: TokenUsage) {
        inputTokens += other.inputTokens
        outputTokens += other.outputTokens
        cacheReadTokens += other.cacheReadTokens
        cacheWriteTokens += other.cacheWriteTokens
        calls += other.calls
    }

    public var totalTokens: Int64 {
        inputTokens + outputTokens + cacheReadTokens + cacheWriteTokens
    }
}

public struct UsageCacheSnapshot: Codable, Sendable, Equatable {
    public struct DBWatermark: Codable, Sendable, Equatable {
        public var mtime: Int64
        public var size: Int64
        public var walSize: Int64
        public var lastGenIdx: Int32
        public var lastStepIdx: Int32
        /// `nil` preserves compatibility with usage caches written before file identity tracking.
        public var device: Int64?
        public var inode: Int64?
    }

    /// Version bump invalidates incompatible cache formats.
    public var version: Int
    public var dbs: [String: DBWatermark]
    /// Key = halfHourEpoch (unixSeconds / 1800) -> [modelName: TokenUsage].
    public var halfHours: [Int64: [String: TokenUsage]]

    public init(
        version: Int = 1,
        dbs: [String: DBWatermark] = [:],
        halfHours: [Int64: [String: TokenUsage]] = [:]
    ) {
        self.version = version
        self.dbs = dbs
        self.halfHours = halfHours
    }
}

/// Incremental reader over `~/.gemini/antigravity/conversations/*.db`.
/// Keys change detection on `(db mtime, db size, wal size)` — never WAL/SHM mtime,
/// because read-only SQLite opens can update WAL/SHM metadata.
public actor LocalUsageScanner {
    public let conversationsDir: URL
    public let cacheURL: URL
    private var cache: UsageCacheSnapshot?
    private static let retentionSeconds: Int64 = 90 * 24 * 3600

    public init(
        conversationsDir: URL = LocalUsageScanner.defaultConversationsDir(),
        cacheURL: URL = LocalUsageScanner.defaultCacheURL()
    ) {
        self.conversationsDir = conversationsDir
        self.cacheURL = cacheURL
    }

    public static func defaultConversationsDir() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/conversations", isDirectory: true)
    }

    public static func defaultCacheURL() -> URL {
        QuotaHistoryStore.appSupportDir().appendingPathComponent("usage_cache.json")
    }

    public func loadCached() -> UsageCacheSnapshot {
        if let cache { return cache }
        if let raw = try? Data(contentsOf: cacheURL),
           let decoded = try? JSONDecoder().decode(UsageCacheSnapshot.self, from: raw),
           decoded.version == 1
        {
            self.cache = decoded
            return decoded
        }
        let empty = UsageCacheSnapshot()
        self.cache = empty
        return empty
    }

    public func refresh(now: Date = Date()) -> UsageCacheSnapshot {
        var current = loadCached()
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: conversationsDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return current
        }

        let cutoffEpoch = (Int64(now.timeIntervalSince1970) - Self.retentionSeconds) / 1800
        var dirty = false
        var seenFiles = Set<String>()

        for url in entries where url.pathExtension == "db" {
            let name = url.lastPathComponent
            seenFiles.insert(name)

            guard let st = Self.statFile(url.path) else { continue }
            let walSize = Self.statFile(url.path + "-wal")?.size ?? 0

            let prev = current.dbs[name]

            if let prev,
               prev.mtime == st.mtime,
               prev.size == st.size,
               prev.walSize == walSize,
               !Self.needsWatermarkReseed(
                   previous: prev,
                   size: st.size,
                   device: st.device,
                   inode: st.inode
               )
            {
                // First observation after upgrading an old cache records its identity without rescanning.
                if prev.device == nil || prev.inode == nil {
                    current.dbs[name] = UsageCacheSnapshot.DBWatermark(
                        mtime: prev.mtime,
                        size: prev.size,
                        walSize: prev.walSize,
                        lastGenIdx: prev.lastGenIdx,
                        lastStepIdx: prev.lastStepIdx,
                        device: st.device,
                        inode: st.inode
                    )
                    dirty = true
                }
                continue
            }

            // Aggregates do not retain a per-database contribution, so adding every row from an ambiguous
            // replacement would double-count usage already present in the cache. Preserve existing history,
            // seed the replacement's high-water marks, and collect only rows appended after this refresh.
            // A same-identity shrink is usually VACUUM or checkpointing, where stable indices make an
            // incremental scan above the previous watermark safe.
            if let prev, Self.needsWatermarkReseed(previous: prev, size: st.size, device: st.device, inode: st.inode) {
                if let markers = Self.databaseWatermarks(at: url) {
                    current.dbs[name] = UsageCacheSnapshot.DBWatermark(
                        mtime: st.mtime,
                        size: st.size,
                        walSize: walSize,
                        lastGenIdx: markers.gen,
                        lastStepIdx: markers.step,
                        device: st.device,
                        inode: st.inode
                    )
                    dirty = true
                }
                continue
            }

            let startGen: Int32 = prev?.lastGenIdx ?? -1
            let startStep: Int32 = prev?.lastStepIdx ?? -1

            if let delta = Self.scanDatabase(
                at: url,
                afterGenIdx: startGen,
                afterStepIdx: startStep,
                fallbackTimestamp: st.mtime
            ) {
                for (halfHour, modelMap) in delta.halfHours where halfHour >= cutoffEpoch {
                    var bucket = current.halfHours[halfHour] ?? [:]
                    for (model, usage) in modelMap {
                        var u = bucket[model] ?? TokenUsage()
                        u.add(usage)
                        bucket[model] = u
                    }
                    current.halfHours[halfHour] = bucket
                }
                current.dbs[name] = UsageCacheSnapshot.DBWatermark(
                    mtime: st.mtime,
                    size: st.size,
                    walSize: walSize,
                    lastGenIdx: max(startGen, delta.maxGenIdx),
                    lastStepIdx: max(startStep, delta.maxStepIdx),
                    device: st.device,
                    inode: st.inode
                )
                dirty = true
            }
        }

        // Remove entries for deleted DBs so metadata doesn't grow forever.
        for key in current.dbs.keys where !seenFiles.contains(key) {
            current.dbs.removeValue(forKey: key)
            dirty = true
        }

        // Prune buckets older than retention window.
        let beforeCount = current.halfHours.count
        current.halfHours = current.halfHours.filter { $0.key >= cutoffEpoch }
        if current.halfHours.count != beforeCount {
            dirty = true
        }

        if dirty {
            self.cache = current
            persist(current)
        }
        return current
    }

    private func persist(_ snapshot: UsageCacheSnapshot) {
        let dir = cacheURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: cacheURL, options: .atomic)
        }
    }

    private struct FileStat {
        let mtime: Int64
        let size: Int64
        let device: Int64
        let inode: Int64
    }

    private static func statFile(_ path: String) -> FileStat? {
        var sb = stat()
        guard stat(path, &sb) == 0 else { return nil }
        return FileStat(
            mtime: Int64(sb.st_mtimespec.tv_sec),
            size: Int64(sb.st_size),
            device: Int64(sb.st_dev),
            inode: Int64(sb.st_ino)
        )
    }

    /// Pure decision helper, kept internal for regression tests.
    static func needsWatermarkReseed(
        previous: UsageCacheSnapshot.DBWatermark,
        size: Int64,
        device: Int64,
        inode: Int64
    ) -> Bool {
        guard let oldDevice = previous.device, let oldInode = previous.inode else { return size < previous.size }
        return oldDevice != device || oldInode != inode
    }

    /// Gets the current high-water marks without reading or aggregating token rows.
    private static func databaseWatermarks(at url: URL) -> (gen: Int32, step: Int32)? {
        guard let db = openReadOnly(url) else { return nil }
        defer { sqlite3_close(db) }

        func maxIndex(in table: String) -> Int32? {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT MAX(idx) FROM \(table)", -1, &statement, nil) == SQLITE_OK else {
                return nil
            }
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW,
                  sqlite3_column_type(statement, 0) != SQLITE_NULL
            else { return -1 }
            return sqlite3_column_int(statement, 0)
        }

        guard let gen = maxIndex(in: "gen_metadata"), let step = maxIndex(in: "steps") else {
            return nil
        }
        return (gen, step)
    }

    private struct DBDelta {
        var halfHours: [Int64: [String: TokenUsage]] = [:]
        var maxGenIdx: Int32
        var maxStepIdx: Int32
    }

    private static func openReadOnly(_ url: URL) -> OpaquePointer? {
        var db: OpaquePointer?
        if sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, db != nil {
            sqlite3_busy_timeout(db, 150)
            // Probe schema once — Apple SQLite declines WAL DBs without sidecars unless immutable=1.
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT 1 FROM sqlite_master LIMIT 1", -1, &stmt, nil) == SQLITE_OK {
                sqlite3_finalize(stmt)
                return db
            }
            sqlite3_finalize(stmt)
            sqlite3_close(db)
            db = nil
        } else if db != nil {
            sqlite3_close(db)
            db = nil
        }

        // Fallback: lock-free immutable open for cleanly checkpointed sidecar-less WAL databases.
        let encoded = url.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? url.path
        let uri = "file:\(encoded)?mode=ro&immutable=1"
        if sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK, db != nil {
            return db
        }
        if db != nil { sqlite3_close(db) }
        return nil
    }

    private static func scanDatabase(
        at url: URL,
        afterGenIdx: Int32,
        afterStepIdx: Int32,
        fallbackTimestamp: Int64
    ) -> DBDelta? {
        guard let db = openReadOnly(url) else { return nil }
        defer { sqlite3_close(db) }

        // Check whether any new gen_metadata rows exist before reading steps.
        var maxGen: Int32 = afterGenIdx
        var checkStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT MAX(idx) FROM gen_metadata", -1, &checkStmt, nil) == SQLITE_OK else {
            return nil
        }
        if sqlite3_step(checkStmt) == SQLITE_ROW, sqlite3_column_type(checkStmt, 0) != SQLITE_NULL {
            maxGen = sqlite3_column_int(checkStmt, 0)
        }
        sqlite3_finalize(checkStmt)

        guard maxGen > afterGenIdx else {
            return DBDelta(halfHours: [:], maxGenIdx: afterGenIdx, maxStepIdx: afterStepIdx)
        }

        // Read gen_metadata rows > afterGenIdx using sqlite3_blob_open seek-skip so huge blobs aren't copied into RAM.
        struct RawGen {
            let idx: Int32
            let parsed: AntigravityTurnProto
        }
        var gens: [RawGen] = []
        var neededExecIDs = Set<String>()

        var rowStmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "SELECT rowid, idx FROM gen_metadata WHERE idx > ? ORDER BY idx ASC",
            -1,
            &rowStmt,
            nil
        ) == SQLITE_OK else {
            return nil
        }
        sqlite3_bind_int(rowStmt, 1, afterGenIdx)

        var blobHandle: OpaquePointer?
        defer {
            if let blobHandle { sqlite3_blob_close(blobHandle) }
            sqlite3_finalize(rowStmt)
        }

        while sqlite3_step(rowStmt) == SQLITE_ROW {
            let rowID = sqlite3_column_int64(rowStmt, 0)
            let idx = sqlite3_column_int(rowStmt, 1)
            if idx > maxGen { maxGen = idx }

            let opened: Bool
            if let existing = blobHandle {
                if sqlite3_blob_reopen(existing, rowID) == SQLITE_OK {
                    opened = true
                } else {
                    sqlite3_blob_close(existing)
                    blobHandle = nil
                    opened = sqlite3_blob_open(db, "main", "gen_metadata", "data", rowID, 0, &blobHandle) == SQLITE_OK
                }
            } else {
                opened = sqlite3_blob_open(db, "main", "gen_metadata", "data", rowID, 0, &blobHandle) == SQLITE_OK
            }

            guard opened, let handle = blobHandle else { continue }
            if let parsed = ProtoBlobReader.parseGenMetadata(blob: handle), parsed.hasUsage {
                gens.append(RawGen(idx: idx, parsed: parsed))
                if let execID = parsed.executionID {
                    neededExecIDs.insert(execID)
                }
            }
        }

        if gens.isEmpty {
            return DBDelta(halfHours: [:], maxGenIdx: maxGen, maxStepIdx: afterStepIdx)
        }

        // Build execution_id -> timestamps map from steps.metadata.
        // Inside each execution, k-th gen pairs with k-th step_type=15 step (99.5% match),
        // falling back to execution's earliest step timestamp.
        var step15Timestamps: [String: [Int64]] = [:]
        var execFirstTimestamp: [String: Int64] = [:]
        var maxStep: Int32 = afterStepIdx

        var stepStmt: OpaquePointer?
        if sqlite3_prepare_v2(
            db,
            "SELECT idx, step_type, metadata FROM steps WHERE metadata IS NOT NULL ORDER BY idx ASC",
            -1,
            &stepStmt,
            nil
        ) == SQLITE_OK {
            defer { sqlite3_finalize(stepStmt) }
            while sqlite3_step(stepStmt) == SQLITE_ROW {
                let sIdx = sqlite3_column_int(stepStmt, 0)
                if sIdx > maxStep { maxStep = sIdx }
                let stepType = sqlite3_column_int(stepStmt, 1)
                guard let ptr = sqlite3_column_blob(stepStmt, 2) else { continue }
                let len = Int(sqlite3_column_bytes(stepStmt, 2))
                guard len > 0 else { continue }
                let bytes = UnsafeBufferPointer(start: ptr.assumingMemoryBound(to: UInt8.self), count: len)
                guard let meta = ProtoBlobReader.parseStepMetadata(bytes: bytes),
                      let execID = meta.executionID,
                      neededExecIDs.contains(execID),
                      let ts = meta.timestampSec
                else { continue }

                if let existing = execFirstTimestamp[execID] {
                    if ts < existing { execFirstTimestamp[execID] = ts }
                } else {
                    execFirstTimestamp[execID] = ts
                }
                if stepType == 15 {
                    step15Timestamps[execID, default: []].append(ts)
                }
            }
        }

        // Pair gens within each execution with step_type=15 timestamps in order.
        var execGenCounter: [String: Int] = [:]
        var delta = DBDelta(halfHours: [:], maxGenIdx: maxGen, maxStepIdx: maxStep)

        for item in gens {
            let turn = item.parsed
            let ts: Int64
            if let execID = turn.executionID {
                let k = execGenCounter[execID, default: 0]
                execGenCounter[execID] = k + 1
                if let list = step15Timestamps[execID], k < list.count {
                    ts = list[k]
                } else if let list = step15Timestamps[execID], let last = list.last {
                    ts = last
                } else if let first = execFirstTimestamp[execID] {
                    ts = first
                } else {
                    ts = turn.embeddedTimestampSec ?? fallbackTimestamp
                }
            } else {
                ts = turn.embeddedTimestampSec ?? fallbackTimestamp
            }

            let halfHour = ts / 1800
            let model = turn.resolvedModelName
            var bucket = delta.halfHours[halfHour] ?? [:]
            var u = bucket[model] ?? TokenUsage()
            u.inputTokens += turn.inputTokens
            u.outputTokens += turn.outputTokens
            u.cacheReadTokens += turn.cacheReadTokens
            u.cacheWriteTokens += turn.cacheWriteTokens
            u.calls += 1
            bucket[model] = u
            delta.halfHours[halfHour] = bucket
        }

        return delta
    }
}

// MARK: - Seek-skip Protobuf Reader

public struct AntigravityTurnProto: Sendable, Equatable {
    public var executionID: String?
    public var modelName: String?
    public var modelEnum: Int64?
    public var inputTokens: Int64 = 0
    public var outputTokens: Int64 = 0
    public var reasoningTokens: Int64 = 0
    public var responseTokens: Int64 = 0
    public var cacheReadTokens: Int64 = 0
    public var cacheWriteTokens: Int64 = 0
    public var embeddedTimestampSec: Int64?

    public var hasUsage: Bool {
        inputTokens > 0 || outputTokens > 0 || cacheReadTokens > 0 || cacheWriteTokens > 0 || modelName != nil
    }

    public var resolvedModelName: String {
        if let modelName, !modelName.isEmpty { return modelName }
        switch modelEnum {
        case 1532, 1535: return "gemini-4-neon"
        case 1530: return "gemini-4-hydrogen-tiered-high"
        case 1531: return "gemini-4-hydrogen-tiered-xhigh"
        case 1427: return "gemini-4-carbon"
        case 1402: return "claude-opus-5-5-high"
        case 1405: return "claude-sonnet-5-5-high"
        default: return modelEnum.map { "model-\($0)" } ?? "unknown"
        }
    }
}

public enum ProtoBlobReader {
    public struct StepMeta: Sendable, Equatable {
        public var executionID: String?
        public var timestampSec: Int64?
    }

    /// Reads `gen_metadata.data` via a small buffered sliding window over `sqlite3_blob`,
    /// seeking past giant prompt/content subfields (`f1.2`, `f1.17`, etc.) without allocating them.
    public static func parseGenMetadata(blob: OpaquePointer) -> AntigravityTurnProto? {
        let totalLen = Int(sqlite3_blob_bytes(blob))
        guard totalLen > 0 else { return nil }
        var stream = BlobStream(blob: blob, length: totalLen)
        return parseGenMetadata(stream: &stream, end: totalLen)
    }

    /// Memory-buffer entry point for unit tests.
    public static func parseGenMetadata(bytes: [UInt8]) -> AntigravityTurnProto? {
        var stream = MemoryStream(bytes: bytes)
        return parseGenMetadata(stream: &stream, end: bytes.count)
    }

    public static func parseStepMetadata(bytes: UnsafeBufferPointer<UInt8>) -> StepMeta? {
        var idx = 0
        let end = bytes.count
        var meta = StepMeta()
        while idx < end {
            guard let tag = readVarint(bytes, &idx, end) else { return nil }
            let field = Int(tag >> 3)
            let wire = Int(tag & 7)
            switch wire {
            case 0:
                guard readVarint(bytes, &idx, end) != nil else { return nil }
            case 1:
                guard idx + 8 <= end else { return nil }
                idx += 8
            case 2:
                guard let lenU = readVarint(bytes, &idx, end),
                      let len = Int(exactly: lenU),
                      len >= 0, idx + len <= end
                else { return nil }
                let subStart = idx
                let subEnd = idx + len
                idx = subEnd
                if field == 1 {
                    var sIdx = subStart
                    while sIdx < subEnd {
                        guard let st = readVarint(bytes, &sIdx, subEnd) else { break }
                        let sf = Int(st >> 3)
                        let sw = Int(st & 7)
                        if sw == 0, let v = readVarint(bytes, &sIdx, subEnd) {
                            if sf == 1, v > 0, v <= 253_402_300_799 {
                                meta.timestampSec = Int64(v)
                            }
                        } else if !skipWire(sw, bytes, &sIdx, subEnd) {
                            break
                        }
                    }
                } else if field == 12 {
                    let slice = UnsafeBufferPointer(rebasing: bytes[subStart..<subEnd])
                    if let s = String(bytes: slice, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !s.isEmpty
                    {
                        meta.executionID = s
                    }
                }
            case 5:
                guard idx + 4 <= end else { return nil }
                idx += 4
            default:
                return nil
            }
            if meta.executionID != nil && meta.timestampSec != nil {
                break
            }
        }
        return meta
    }

    private protocol SeekableProtoStream {
        var offset: Int { get set }
        mutating func readByte() -> UInt8?
        mutating func readBytes(count: Int) -> [UInt8]?
        mutating func skip(count: Int) -> Bool
    }

    private struct BlobStream: SeekableProtoStream {
        let blob: OpaquePointer
        let length: Int
        var offset: Int = 0
        private var buf = [UInt8](repeating: 0, count: 4096)
        private var bufStart: Int = 0
        private var bufEnd: Int = 0

        init(blob: OpaquePointer, length: Int) {
            self.blob = blob
            self.length = length
        }

        mutating func readByte() -> UInt8? {
            guard offset < length else { return nil }
            if offset < bufStart || offset >= bufEnd {
                let toRead = min(buf.count, length - offset)
                guard toRead > 0 else { return nil }
                let rc = buf.withUnsafeMutableBytes { ptr in
                    sqlite3_blob_read(blob, ptr.baseAddress, Int32(toRead), Int32(offset))
                }
                guard rc == SQLITE_OK else { return nil }
                bufStart = offset
                bufEnd = offset + toRead
            }
            let b = buf[offset - bufStart]
            offset += 1
            return b
        }

        mutating func readBytes(count: Int) -> [UInt8]? {
            guard count >= 0, offset + count <= length else { return nil }
            if count == 0 { return [] }
            if offset >= bufStart && offset + count <= bufEnd {
                let slice = Array(buf[(offset - bufStart)..<(offset - bufStart + count)])
                offset += count
                return slice
            }
            var out = [UInt8](repeating: 0, count: count)
            let rc = out.withUnsafeMutableBytes { ptr in
                sqlite3_blob_read(blob, ptr.baseAddress, Int32(count), Int32(offset))
            }
            guard rc == SQLITE_OK else { return nil }
            offset += count
            return out
        }

        mutating func skip(count: Int) -> Bool {
            guard count >= 0, offset + count <= length else { return false }
            offset += count
            return true
        }
    }

    private struct MemoryStream: SeekableProtoStream {
        let bytes: [UInt8]
        var offset: Int = 0

        mutating func readByte() -> UInt8? {
            guard offset < bytes.count else { return nil }
            let b = bytes[offset]
            offset += 1
            return b
        }

        mutating func readBytes(count: Int) -> [UInt8]? {
            guard count >= 0, offset + count <= bytes.count else { return nil }
            let out = Array(bytes[offset..<(offset + count)])
            offset += count
            return out
        }

        mutating func skip(count: Int) -> Bool {
            guard count >= 0, offset + count <= bytes.count else { return false }
            offset += count
            return true
        }
    }

    private static func readVarint<S: SeekableProtoStream>(_ s: inout S, end: Int) -> UInt64? {
        var result: UInt64 = 0
        for shift in stride(from: 0, through: 63, by: 7) {
            guard s.offset < end, let b = s.readByte() else { return nil }
            if shift == 63, b > 1 { return nil }
            result |= UInt64(b & 0x7F) << shift
            if (b & 0x80) == 0 { return result }
        }
        return nil
    }

    private static func skipField<S: SeekableProtoStream>(wire: Int, _ s: inout S, end: Int) -> Bool {
        switch wire {
        case 0: return readVarint(&s, end: end) != nil
        case 1: return s.offset + 8 <= end && s.skip(count: 8)
        case 2:
            guard let lenU = readVarint(&s, end: end), let len = Int(exactly: lenU), s.offset + len <= end else {
                return false
            }
            return s.skip(count: len)
        case 5: return s.offset + 4 <= end && s.skip(count: 4)
        default: return false
        }
    }

    private static func parseGenMetadata<S: SeekableProtoStream>(stream s: inout S, end: Int) -> AntigravityTurnProto? {
        var turn = AntigravityTurnProto()
        var foundChat = false
        while s.offset < end {
            guard let tag = readVarint(&s, end: end) else { return nil }
            let field = Int(tag >> 3)
            let wire = Int(tag & 7)
            if wire == 2, field == 1 {
                guard let lenU = readVarint(&s, end: end), let len = Int(exactly: lenU), s.offset + len <= end else {
                    return nil
                }
                foundChat = true
                let chatEnd = s.offset + len
                parseChat(stream: &s, end: chatEnd, turn: &turn)
                s.offset = chatEnd
            } else if wire == 2, field == 4 {
                guard let lenU = readVarint(&s, end: end), let len = Int(exactly: lenU),
                      len <= 256, let bytes = s.readBytes(count: len)
                else {
                    if !skipField(wire: wire, &s, end: end) { return nil }
                    continue
                }
                if let str = String(bytes: bytes, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !str.isEmpty
                {
                    turn.executionID = str
                }
            } else {
                guard skipField(wire: wire, &s, end: end) else { return nil }
            }
        }
        guard foundChat else { return nil }
        if turn.outputTokens == 0 && (turn.reasoningTokens > 0 || turn.responseTokens > 0) {
            turn.outputTokens = turn.reasoningTokens + turn.responseTokens
        }
        return turn
    }

    private static func parseChat<S: SeekableProtoStream>(
        stream s: inout S,
        end: Int,
        turn: inout AntigravityTurnProto
    ) {
        while s.offset < end {
            guard let tag = readVarint(&s, end: end) else { return }
            let field = Int(tag >> 3)
            let wire = Int(tag & 7)
            switch (field, wire) {
            case (3, 0):
                if let v = readVarint(&s, end: end) {
                    turn.modelEnum = Int64(bitPattern: v)
                }
            case (4, 2):
                guard let lenU = readVarint(&s, end: end), let len = Int(exactly: lenU), s.offset + len <= end else {
                    return
                }
                let uEnd = s.offset + len
                parseUsage(stream: &s, end: uEnd, turn: &turn)
                s.offset = uEnd
            case (9, 2):
                guard let lenU = readVarint(&s, end: end), let len = Int(exactly: lenU), s.offset + len <= end else {
                    return
                }
                let gEnd = s.offset + len
                parseGeneration(stream: &s, end: gEnd, turn: &turn)
                s.offset = gEnd
            case (19, 2):
                guard let lenU = readVarint(&s, end: end), let len = Int(exactly: lenU),
                      len <= 256, let bytes = s.readBytes(count: len)
                else {
                    _ = skipField(wire: wire, &s, end: end)
                    continue
                }
                if let str = String(bytes: bytes, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !str.isEmpty
                {
                    turn.modelName = str
                }
            default:
                guard skipField(wire: wire, &s, end: end) else { return }
            }
        }
    }

    private static func parseUsage<S: SeekableProtoStream>(
        stream s: inout S,
        end: Int,
        turn: inout AntigravityTurnProto
    ) {
        while s.offset < end {
            guard let tag = readVarint(&s, end: end) else { return }
            let field = Int(tag >> 3)
            let wire = Int(tag & 7)
            if wire == 0, let v = readVarint(&s, end: end) {
                let iv = Int64(min(v, UInt64(Int64.max)))
                switch field {
                case 1: turn.modelEnum = iv
                case 2: turn.inputTokens = iv
                case 3: turn.outputTokens = iv
                case 4: turn.cacheWriteTokens = iv
                case 5: turn.cacheReadTokens = iv
                case 9: turn.reasoningTokens = iv
                case 10: turn.responseTokens = iv
                default: break
                }
            } else {
                guard skipField(wire: wire, &s, end: end) else { return }
            }
        }
    }

    private static func parseGeneration<S: SeekableProtoStream>(
        stream s: inout S,
        end: Int,
        turn: inout AntigravityTurnProto
    ) {
        while s.offset < end {
            guard let tag = readVarint(&s, end: end) else { return }
            let field = Int(tag >> 3)
            let wire = Int(tag & 7)
            if field == 4, wire == 2 {
                guard let lenU = readVarint(&s, end: end), let len = Int(exactly: lenU), s.offset + len <= end else {
                    return
                }
                let tEnd = s.offset + len
                while s.offset < tEnd {
                    guard let tt = readVarint(&s, end: tEnd) else { break }
                    let tf = Int(tt >> 3)
                    let tw = Int(tt & 7)
                    if tf == 1, tw == 0, let sec = readVarint(&s, end: tEnd),
                       sec > 0, sec <= 253_402_300_799
                    {
                        turn.embeddedTimestampSec = Int64(sec)
                    } else if !skipField(wire: tw, &s, end: tEnd) {
                        break
                    }
                }
                s.offset = tEnd
            } else {
                guard skipField(wire: wire, &s, end: end) else { return }
            }
        }
    }

    private static func readVarint(_ bytes: UnsafeBufferPointer<UInt8>, _ idx: inout Int, _ end: Int) -> UInt64? {
        var result: UInt64 = 0
        for shift in stride(from: 0, through: 63, by: 7) {
            guard idx < end else { return nil }
            let b = bytes[idx]
            idx += 1
            if shift == 63, b > 1 { return nil }
            result |= UInt64(b & 0x7F) << shift
            if (b & 0x80) == 0 { return result }
        }
        return nil
    }

    private static func skipWire(_ wire: Int, _ bytes: UnsafeBufferPointer<UInt8>, _ idx: inout Int, _ end: Int) -> Bool {
        switch wire {
        case 0: return readVarint(bytes, &idx, end) != nil
        case 1:
            guard idx + 8 <= end else { return false }
            idx += 8
            return true
        case 2:
            guard let lenU = readVarint(bytes, &idx, end), let len = Int(exactly: lenU), idx + len <= end else {
                return false
            }
            idx += len
            return true
        case 5:
            guard idx + 4 <= end else { return false }
            idx += 4
            return true
        default: return false
        }
    }
}
