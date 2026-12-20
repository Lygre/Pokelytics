import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

enum StableJSON {
    static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    /// Core encodes explicit stats as sets, and scenario Speed as interleaved
    /// UUID/value pairs. These are the only unordered arrays in the input DTO.
    /// Preserve all other order, including moves, goals, members and trials.
    static func normalized(_ value: some Encodable) throws -> Data {
        func normalize(_ value: Any) throws -> Any {
            if let list = value as? [Any] { return try list.map(normalize) }
            guard var object = value as? [String: Any] else { return value }
            for key in ["explicitEVStats", "explicitIVStats"] {
                if let stats = object[key] as? [String] { object[key] = stats.sorted() }
            }
            if let speed = object["speed"] as? [Any], object["withAbilities"] != nil {
                var pairs = [(String, Any)]()
                for i in stride(from: 0, to: speed.count, by: 2) {
                    guard i + 1 < speed.count, let id = speed[i] as? String else {
                        throw BenchmarkError("Unexpected scenario Speed encoding")
                    }
                    pairs.append((id, speed[i + 1]))
                }
                object["speed"] = pairs.sorted { $0.0 < $1.0 }.flatMap { [$0.0, $0.1] }
            }
            return try object.mapValues(normalize)
        }
        let json = try JSONSerialization.jsonObject(with: encode(value))
        return try JSONSerialization.data(withJSONObject: normalize(json), options: [.sortedKeys, .withoutEscapingSlashes])
    }

    static func sha256(_ data: Data) throws -> String {
        #if canImport(CryptoKit)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #else
        // Linux release packaging uses only Python's standard library.
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-c", "import hashlib,sys; print(hashlib.sha256(sys.stdin.buffer.read()).hexdigest())"]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: data)
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw BenchmarkError("SHA-256 requires python3") }
        return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #endif
    }
}
