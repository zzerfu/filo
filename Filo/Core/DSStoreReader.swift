import Foundation

/// Minimal read-only parser for Finder `.DS_Store` ("Bud1") files.
/// Extracts the records needed to reproduce a DMG's built-in icon-view layout:
/// per-file `Iloc` positions plus the root "." records `icvp` / `bwsp` / `vstl` / `pict` / `BKGD`.
///
/// On-disk structure (matches Finder and the `ds_store` reference implementation):
/// 1. 36-byte header → allocator root block (address relative to byte 4, explicit size).
/// 2. Allocator root: block-offset table (padded to 256 entries) + TOC; the TOC entry
///    "DSDB" names the superblock by its index into the offset table.
/// 3. DSDB superblock: (root, levels, records, nodes, pageSize); `root` indexes the table.
/// 4. B-tree blocks: leaf = full entries; internal = [child index][pivot entry] pairs
///    plus a rightmost child (`next`). Child pointers are table indices, not addresses.
/// Encoded table offsets pack the block size into the low 5 bits (size = 1 << bits).
public enum DSStoreReader {
    public enum Value: Sendable, Equatable {
        case bool(Bool)
        case integer(Int64)
        case blob(Data)
        case string(String)
        case typeCode(String)
        case date(Date)
    }

    public struct Record: Sendable {
        public let filename: String
        public let key: String
        public let value: Value

        public init(filename: String, key: String, value: Value) {
            self.filename = filename
            self.key = key
            self.value = value
        }
    }

    public enum ReadError: Error {
        case malformed
    }

    public static func read(url: URL) throws -> [Record] {
        try parse(data: Data(contentsOf: url, options: .mappedIfSafe))
    }

    public static func parse(data: Data) throws -> [Record] {
        let bytes = [UInt8](data)
        guard bytes.count >= 36,
              uint32(bytes, 0) == 1,
              fourCC(bytes, 4) == "Bud1" else {
            throw ReadError.malformed
        }

        // Header: allocator root address (size bits already stripped) + explicit size, repeated.
        let allocOffset = uint32(bytes, 8)
        let allocSize = Int(uint32(bytes, 12))
        guard uint32(bytes, 16) == allocOffset else { throw ReadError.malformed }
        let allocAddr = Int(allocOffset) + 4
        guard allocSize >= 8, allocAddr + allocSize <= bytes.count else { throw ReadError.malformed }
        let allocEnd = allocAddr + allocSize

        // Allocator root: offset table (padded to a multiple of 256), then the TOC.
        var pos = allocAddr
        let blockCount = Int(uint32(bytes, pos))
        pos += 8 // count + unknown
        guard blockCount > 0, blockCount <= 100_000 else { throw ReadError.malformed }
        let paddedCount = (blockCount + 255) & ~255
        guard pos + paddedCount * 4 <= allocEnd else { throw ReadError.malformed }
        var offsets: [UInt32] = []
        offsets.reserveCapacity(blockCount)
        for index in 0..<blockCount {
            offsets.append(uint32(bytes, pos + index * 4))
        }
        pos += paddedCount * 4

        guard pos + 4 <= allocEnd else { throw ReadError.malformed }
        let tocCount = Int(uint32(bytes, pos))
        pos += 4
        guard tocCount <= 1024 else { throw ReadError.malformed }
        var dsdbIndex: Int?
        for _ in 0..<tocCount {
            guard pos + 1 <= allocEnd else { throw ReadError.malformed }
            let nameLength = Int(bytes[pos])
            pos += 1
            guard nameLength <= 64, pos + nameLength + 4 <= allocEnd else { throw ReadError.malformed }
            let name = String(decoding: bytes[pos ..< pos + nameLength], as: UTF8.self)
            pos += nameLength
            let value = uint32(bytes, pos)
            pos += 4
            if name == "DSDB" {
                dsdbIndex = Int(value)
            }
        }
        guard let dsdbIndex, dsdbIndex < blockCount else { throw ReadError.malformed }

        // DSDB superblock: first word is the B-tree root's index into the offset table.
        let (superAddr, superSize) = try blockLocation(offsets[dsdbIndex], bytes: bytes)
        guard superSize >= 20, superAddr + 20 <= bytes.count else { throw ReadError.malformed }
        let rootIndex = Int(uint32(bytes, superAddr))
        guard rootIndex < blockCount else { throw ReadError.malformed }

        var records: [Record] = []
        var visited = Set<Int>()
        try walkBlock(
            tableIndex: rootIndex,
            offsets: offsets,
            bytes: bytes,
            records: &records,
            visited: &visited,
            depth: 0
        )
        return records
    }

    // MARK: - Block addressing

    /// Encoded table offset: address (relative to byte 4) in the high bits, size = 1 << low 5 bits.
    private static func blockLocation(_ offset: UInt32, bytes: [UInt8]) throws -> (address: Int, size: Int) {
        let sizeBits = offset & 0x1F
        guard sizeBits >= 5, sizeBits <= 20 else { throw ReadError.malformed }
        let size = 1 << Int(sizeBits)
        let address = Int(offset & ~UInt32(0x1F)) + 4
        guard address + size <= bytes.count else { throw ReadError.malformed }
        return (address, size)
    }

    // MARK: - B-tree traversal

    private static func walkBlock(
        tableIndex: Int,
        offsets: [UInt32],
        bytes: [UInt8],
        records: inout [Record],
        visited: inout Set<Int>,
        depth: Int
    ) throws {
        guard depth < 64, tableIndex >= 0, tableIndex < offsets.count else { throw ReadError.malformed }
        let (address, size) = try blockLocation(offsets[tableIndex], bytes: bytes)
        guard visited.insert(address).inserted else { return }
        let end = address + size
        guard address + 8 <= end else { throw ReadError.malformed }

        let next = uint32(bytes, address)
        let count = uint32(bytes, address + 4)
        guard count <= 100_000 else { throw ReadError.malformed }
        var pos = address + 8

        if next != 0 {
            // Internal node: per slot a child table index followed by a full pivot entry;
            // `next` is the rightmost child. In-order traversal yields sorted records.
            for _ in 0..<count {
                guard pos + 4 <= end else { throw ReadError.malformed }
                let childIndex = Int(uint32(bytes, pos))
                pos += 4
                try walkBlock(tableIndex: childIndex, offsets: offsets, bytes: bytes, records: &records, visited: &visited, depth: depth + 1)
                records.append(try readEntry(bytes: bytes, pos: &pos, end: end))
            }
            try walkBlock(tableIndex: Int(next), offsets: offsets, bytes: bytes, records: &records, visited: &visited, depth: depth + 1)
            return
        }

        for _ in 0..<count {
            records.append(try readEntry(bytes: bytes, pos: &pos, end: end))
        }
    }

    private static func readEntry(bytes: [UInt8], pos: inout Int, end: Int) throws -> Record {
        guard pos + 4 <= end else { throw ReadError.malformed }
        let nameLength = Int(uint32(bytes, pos))
        pos += 4
        guard nameLength <= 255, pos + nameLength * 2 <= end else { throw ReadError.malformed }
        let filename = String(data: Data(bytes[pos ..< pos + nameLength * 2]), encoding: .utf16BigEndian) ?? ""
        pos += nameLength * 2

        guard pos + 8 <= end else { throw ReadError.malformed }
        let key = fourCC(bytes, pos)
        pos += 4
        let valueType = fourCC(bytes, pos)
        pos += 4

        let value: Value
        switch valueType {
        case "bool":
            guard pos + 1 <= end else { throw ReadError.malformed }
            value = .bool((bytes[pos] & 0x01) == 1)
            pos += 1
        case "long", "shor":
            guard pos + 4 <= end else { throw ReadError.malformed }
            value = .integer(Int64(uint32(bytes, pos)))
            pos += 4
        case "blob":
            guard pos + 4 <= end else { throw ReadError.malformed }
            let length = Int(uint32(bytes, pos))
            pos += 4
            guard length <= end - pos else { throw ReadError.malformed }
            value = .blob(Data(bytes[pos ..< pos + length]))
            pos += length
        case "dutc":
            guard pos + 8 <= end else { throw ReadError.malformed }
            let raw = uint64(bytes, pos)
            pos += 8
            // 1/65536 s since 1904-01-01; convert to Unix epoch.
            value = .date(Date(timeIntervalSince1970: Double(raw) / 65536.0 - 2_082_844_800.0))
        case "type":
            guard pos + 4 <= end else { throw ReadError.malformed }
            value = .typeCode(fourCC(bytes, pos))
            pos += 4
        case "comp":
            guard pos + 8 <= end else { throw ReadError.malformed }
            value = .integer(Int64(bitPattern: uint64(bytes, pos)))
            pos += 8
        case "ustr":
            guard pos + 4 <= end else { throw ReadError.malformed }
            let charCount = Int(uint32(bytes, pos))
            pos += 4
            guard charCount <= 4096, pos + charCount * 2 <= end else { throw ReadError.malformed }
            value = .string(String(data: Data(bytes[pos ..< pos + charCount * 2]), encoding: .utf16BigEndian) ?? "")
            pos += charCount * 2
        default:
            throw ReadError.malformed
        }
        return Record(filename: filename, key: key, value: value)
    }

    // MARK: - Big-endian primitives

    private static func uint32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private static func uint64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        (UInt64(uint32(bytes, offset)) << 32) | UInt64(uint32(bytes, offset + 4))
    }

    private static func fourCC(_ bytes: [UInt8], _ offset: Int) -> String {
        String(decoding: bytes[offset ..< offset + 4], as: UTF8.self)
    }
}