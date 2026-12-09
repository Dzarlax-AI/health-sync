import Foundation

/// A minimal ZIP writer without third-party code. Entries are streamed to
/// disk one at a time (raw DEFLATE via Foundation, or stored when that is not
/// smaller), so an export holds one request body in memory and produces one
/// file to share. ZIP64 is not supported: the archive stays below 4 GiB and
/// 65 535 entries.
final class ZipArchiveWriter {
    enum ZipError: Error, Equatable { case tooLarge, finished, malformed, checksum }

    let url: URL
    private let handle: FileHandle
    private var central = Data()
    private var entryCount = 0
    private var offset: UInt64 = 0
    private var isFinished = false
    private let dosTime: UInt16
    private let dosDate: UInt16

    init(url: URL, date: Date = Date()) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        handle = try FileHandle(forWritingTo: url)
        (dosTime, dosDate) = Self.dosDateTime(date)
    }

    deinit { try? handle.close() }

    /// Bytes written to the archive so far.
    var bytesWritten: UInt64 { offset }

    func add(_ name: String, _ data: Data) throws {
        guard !isFinished else { throw ZipError.finished }
        let nameBytes = Data(name.utf8)
        let crc = CRC32.checksum(data)
        let deflated = (try? (data as NSData).compressed(using: .zlib) as Data) ?? data
        let useDeflate = deflated.count < data.count
        let payload = useDeflate ? deflated : data
        let method: UInt16 = useDeflate ? 8 : 0
        let headerSize = UInt64(30 + nameBytes.count)
        guard entryCount < Int(UInt16.max) - 1, data.count < Int(UInt32.max),
              offset + headerSize + UInt64(payload.count) < UInt64(UInt32.max) else { throw ZipError.tooLarge }

        var local = Data()
        local.le32(0x0403_4b50); local.le16(20); local.le16(0x0800); local.le16(method)
        local.le16(dosTime); local.le16(dosDate); local.le32(crc)
        local.le32(UInt32(payload.count)); local.le32(UInt32(data.count))
        local.le16(UInt16(nameBytes.count)); local.le16(0)
        local.append(nameBytes)
        try handle.write(contentsOf: local)
        try handle.write(contentsOf: payload)

        central.le32(0x0201_4b50); central.le16(20); central.le16(20); central.le16(0x0800); central.le16(method)
        central.le16(dosTime); central.le16(dosDate); central.le32(crc)
        central.le32(UInt32(payload.count)); central.le32(UInt32(data.count))
        central.le16(UInt16(nameBytes.count)); central.le16(0); central.le16(0); central.le16(0); central.le16(0)
        central.le32(0); central.le32(UInt32(offset))
        central.append(nameBytes)

        offset += headerSize + UInt64(payload.count)
        entryCount += 1
    }

    /// Writes the central directory and closes the file.
    func finish() throws {
        guard !isFinished else { return }
        guard offset + UInt64(central.count) < UInt64(UInt32.max) else { throw ZipError.tooLarge }
        var end = Data()
        end.le32(0x0605_4b50); end.le16(0); end.le16(0)
        end.le16(UInt16(entryCount)); end.le16(UInt16(entryCount))
        end.le32(UInt32(central.count)); end.le32(UInt32(offset)); end.le16(0)
        try handle.write(contentsOf: central)
        try handle.write(contentsOf: end)
        try handle.close()
        offset += UInt64(central.count + end.count)
        isFinished = true
    }

    private static func dosDateTime(_ date: Date) -> (UInt16, UInt16) {
        let parts = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
        let year = max(1980, min(2107, parts.year ?? 1980))
        let time = UInt16((parts.hour ?? 0) << 11 | (parts.minute ?? 0) << 5 | (parts.second ?? 0) / 2)
        let day = UInt16((year - 1980) << 9 | (parts.month ?? 1) << 5 | (parts.day ?? 1))
        return (time, day)
    }
}

/// Reads archives written by `ZipArchiveWriter` (tests and checks).
enum ZipArchiveReader {
    static func entries(_ archive: Data) throws -> [(name: String, data: Data)] {
        let bytes = [UInt8](archive)
        func u16(_ at: Int) throws -> Int {
            guard at + 2 <= bytes.count else { throw ZipArchiveWriter.ZipError.malformed }
            return Int(bytes[at]) | Int(bytes[at + 1]) << 8
        }
        func u32(_ at: Int) throws -> Int {
            let low = try u16(at), high = try u16(at + 2)
            return low | high << 16
        }
        let endAt = bytes.count - 22
        guard endAt >= 0, try u32(endAt) == 0x0605_4b50 else { throw ZipArchiveWriter.ZipError.malformed }
        let count = try u16(endAt + 10)
        var at = try u32(endAt + 16)
        var result: [(String, Data)] = []
        for _ in 0..<count {
            guard try u32(at) == 0x0201_4b50 else { throw ZipArchiveWriter.ZipError.malformed }
            let method = try u16(at + 10), crc = UInt32(try u32(at + 16))
            let size = try u32(at + 20), nameLength = try u16(at + 28)
            let extra = try u16(at + 30), comment = try u16(at + 32), local = try u32(at + 42)
            guard at + 46 + nameLength <= bytes.count else { throw ZipArchiveWriter.ZipError.malformed }
            let name = String(decoding: bytes[(at + 46)..<(at + 46 + nameLength)], as: UTF8.self)
            let localName = try u16(local + 26), localExtra = try u16(local + 28)
            let start = local + 30 + localName + localExtra
            guard start + size <= bytes.count else { throw ZipArchiveWriter.ZipError.malformed }
            let payload = Data(bytes[start..<(start + size)])
            let data = method == 8 ? try (payload as NSData).decompressed(using: .zlib) as Data : payload
            guard CRC32.checksum(data) == crc else { throw ZipArchiveWriter.ZipError.checksum }
            result.append((name, data))
            at += 46 + nameLength + extra + comment
        }
        return result
    }
}

/// CRC-32 (IEEE 802.3), as ZIP requires.
enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
        return value
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { raw in
            for byte in raw.bindMemory(to: UInt8.self) {
                crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFF_FFFF
    }
}

private extension Data {
    mutating func le16(_ value: UInt16) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
    mutating func le32(_ value: UInt32) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
}

/// `manifest.json` of a history export archive.
struct HistoryExportManifest: Codable, Equatable {
    struct Counts: Codable, Equatable {
        var sleep = 0
        var metrics = 0
        var workouts = 0
    }
    var appVersion: String
    var build: String
    var timeZone: String
    var depth: String
    var plannedChunks: Int
    var requests: Counts
    var createdAt: String
    /// The `X-Sync-Session-Total` the last request carries: the distinct
    /// `/health` chunk numbers written (workouts are not part of the session).
    var sessionTotal: Int? = nil
    /// Chunks split before writing because they were over the size target.
    var splits: Int? = nil
    /// Pieces too large to send at their smallest size (never written).
    var tooLarge: [String]? = nil
    /// Debug: sleep samples in the export window per source bundle, year and
    /// sleep value, read before any session building.
    var sleepSources: [String: [String: [String: Int]]]? = nil

    enum CodingKeys: String, CodingKey {
        case appVersion = "app_version", build, timeZone = "time_zone", depth
        case plannedChunks = "planned_chunks", requests, createdAt = "created_at"
        case sessionTotal = "session_total", splits, tooLarge = "too_large", sleepSources = "sleep_sources"
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}
