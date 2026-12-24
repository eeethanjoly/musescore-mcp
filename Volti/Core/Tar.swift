import Foundation

/// Archive TAR minimale (ustar). Windows, macOS et Linux savent l'ouvrir :
/// une sauvegarde de Volti reste lisible même sans Volti.
enum Tar {
    enum Failure: Error, Equatable { case notAnArchive, truncated, unsafePath(String) }

    static func write(entries: [(path: String, file: URL)], to destination: URL) throws {
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let out = try FileHandle(forWritingTo: destination)
        defer { try? out.close() }
        for entry in entries {
            let attributes = try FileManager.default.attributesOfItem(atPath: entry.file.path)
            let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
            try out.write(contentsOf: header(path: entry.path, size: size))
            let input = try FileHandle(forReadingFrom: entry.file)
            defer { try? input.close() }
            var written = 0
            while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
                try out.write(contentsOf: chunk)
                written += chunk.count
            }
            guard written == size else { throw Failure.truncated }
            let rest = size % 512
            if rest > 0 { try out.write(contentsOf: Data(count: 512 - rest)) }
        }
        try out.write(contentsOf: Data(count: 1024))
    }

    static func extract(_ archive: URL, to directory: URL) throws -> [String] {
        let input = try FileHandle(forReadingFrom: archive)
        defer { try? input.close() }
        var paths: [String] = []
        while true {
            guard let head = try input.read(upToCount: 512), !head.isEmpty else { break }
            guard head.count == 512 else { throw Failure.truncated }
            if head.allSatisfy({ $0 == 0 }) { break }
            let bytes = [UInt8](head)
            guard checksum(bytes) == octal(bytes[148..<156]) else { throw Failure.notAnArchive }
            let name = string(bytes[0..<100])
            let prefix = string(bytes[345..<500])
            let path = prefix.isEmpty ? name : prefix + "/" + name
            let size = octal(bytes[124..<136])
            let type = bytes[156]
            // Un chemin piégé ne doit jamais sortir du dossier.
            let parts = path.split(separator: "/")
            guard !path.hasPrefix("/"), !parts.contains("..") else { throw Failure.unsafePath(path) }
            if type == UInt8(ascii: "0") || type == 0 {
                let target = directory.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: target.path, contents: nil)
                let out = try FileHandle(forWritingTo: target)
                defer { try? out.close() }
                var left = size
                while left > 0 {
                    guard let chunk = try input.read(upToCount: min(left, 1 << 20)), !chunk.isEmpty else { throw Failure.truncated }
                    try out.write(contentsOf: chunk)
                    left -= chunk.count
                }
                paths.append(path)
            } else if size > 0 {
                try input.seek(toOffset: try input.offset() + UInt64(size))
            }
            let rest = size % 512
            if rest > 0 { _ = try input.read(upToCount: 512 - rest) }
        }
        return paths
    }

    private static func header(path: String, size: Int) throws -> Data {
        var block = [UInt8](repeating: 0, count: 512)
        var name = Array(path.utf8)
        var prefix: [UInt8] = []
        if name.count > 100 {
            // Le format coupe un long chemin à une barre oblique.
            guard let cut = name.indices.reversed().first(where: { name[$0] == UInt8(ascii: "/") && name.count - $0 - 1 <= 100 && $0 <= 155 }) else {
                throw Failure.unsafePath(path)
            }
            prefix = Array(name[..<cut])
            name = Array(name[(cut + 1)...])
        }
        func put(_ bytes: [UInt8], at offset: Int) { for (i, b) in bytes.enumerated() { block[offset + i] = b } }
        func putOctal(_ value: Int, at offset: Int, digits: Int) {
            let text = String(value, radix: 8)
            put(Array(String(repeating: "0", count: max(0, digits - text.count)).utf8) + Array(text.utf8), at: offset)
        }
        put(name, at: 0)
        putOctal(0o644, at: 100, digits: 7)
        putOctal(0, at: 108, digits: 7)
        putOctal(0, at: 116, digits: 7)
        putOctal(size, at: 124, digits: 11)
        putOctal(Int(Date().timeIntervalSince1970), at: 136, digits: 11)
        block[156] = UInt8(ascii: "0")
        put(Array("ustar".utf8), at: 257)
        put(Array("00".utf8), at: 263)
        put(prefix, at: 345)
        putOctal(checksum(block), at: 148, digits: 6)
        block[154] = 0
        block[155] = UInt8(ascii: " ")
        return Data(block)
    }

    private static func checksum(_ block: [UInt8]) -> Int {
        var sum = 0
        for (i, b) in block.enumerated() { sum += (148..<156).contains(i) ? 32 : Int(b) }
        return sum
    }

    private static func octal(_ slice: ArraySlice<UInt8>) -> Int {
        var value = 0
        for b in slice {
            if b >= UInt8(ascii: "0"), b <= UInt8(ascii: "7") { value = value * 8 + Int(b - UInt8(ascii: "0")) }
            else if value > 0 || b == 0 { break }
        }
        return value
    }

    private static func string(_ slice: ArraySlice<UInt8>) -> String {
        String(decoding: slice.prefix { $0 != 0 }, as: UTF8.self)
    }
}
