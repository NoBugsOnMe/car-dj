import Foundation

/// The recorder leaves 24 kB of empty space in its files, three times as much as the sound of a short request takes.
/// Without it a request fits into the first few packets, which saves a round trip on the road.
enum M4A {
    private typealias Atom = (kind: String, at: Int, size: Int)

    /// The same recording without the empty space; unchanged when anything about the file is unusual.
    static func slim(_ data: Data) -> Data {
        var bytes = [UInt8](data)
        guard let top = atoms(bytes, 0, bytes.count) else { return data }
        let empty = top.filter { ["free", "skip", "wide"].contains($0.kind) }, sound = top.filter { $0.kind == "mdat" }
        guard !empty.isEmpty, sound.count == 1, let s = sound.first else { return data }
        // the index says where in the file each piece of sound begins: those places move
        var moved = 0
        guard move(&bytes, 0, bytes.count, empty, s, &moved), moved > 0 else { return data }
        var out = Data(capacity: bytes.count)
        for a in top where !empty.contains(where: { $0.at == a.at }) { out.append(contentsOf: bytes[a.at..<a.at + a.size]) }
        return out
    }

    private static func number(_ b: [UInt8], _ at: Int) -> Int {
        Int(b[at]) << 24 | Int(b[at + 1]) << 16 | Int(b[at + 2]) << 8 | Int(b[at + 3])
    }

    /// The parts of a file, or of a part; nil when they don't add up.
    private static func atoms(_ b: [UInt8], _ from: Int, _ end: Int) -> [Atom]? {
        var out: [Atom] = [], at = from
        while at < end {
            guard at + 8 <= end else { return nil }
            let size = number(b, at)
            guard size >= 8, at + size <= end else { return nil }
            out.append((String(decoding: b[at + 4..<at + 8], as: UTF8.self), at, size))
            at += size
        }
        return out
    }

    private static func move(_ b: inout [UInt8], _ from: Int, _ end: Int, _ empty: [Atom], _ sound: Atom, _ moved: inout Int) -> Bool {
        guard let inner = atoms(b, from, end) else { return false }
        for a in inner {
            switch a.kind {
            case "moov", "trak", "mdia", "minf", "stbl":
                guard move(&b, a.at + 8, a.at + a.size, empty, sound, &moved) else { return false }
            case "co64":
                return false
            case "stco":
                guard a.size >= 16, case let count = number(b, a.at + 12), a.size == 16 + 4 * count else { return false }
                for i in 0..<count {
                    let p = a.at + 16 + 4 * i, place = number(b, p)
                    guard place >= sound.at + 8, place < sound.at + sound.size else { return false }
                    let new = place - empty.filter { $0.at < place }.reduce(0) { $0 + $1.size }
                    for k in 0..<4 { b[p + k] = UInt8(truncatingIfNeeded: new >> (24 - 8 * k)) }
                }
                moved += 1
            default: break
            }
        }
        return true
    }
}
