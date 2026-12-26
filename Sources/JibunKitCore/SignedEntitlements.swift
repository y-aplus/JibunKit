import Foundation

/// Reads the entitlements an installed bundle was signed with. The signing
/// tool may rename an App Group, and iOS only opens the signed name.
enum SignedEntitlements {
    static func appGroups(in entitlements: [String: Any]) -> [String] {
        entitlements["com.apple.security.application-groups"] as? [String] ?? []
    }

    static func propertyList(_ data: Data) -> [String: Any]? {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    /// A profile is a signed message around an XML property list.
    static func inProfile(_ data: Data) -> [String: Any]? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        return propertyList(Data(data[start.lowerBound..<end.upperBound]))?["Entitlements"] as? [String: Any]
    }

    /// Finds the XML entitlements in the code signature of a thin 64-bit Mach-O
    /// file. A signature without entitlements gives an empty dictionary.
    static func inExecutable(_ data: Data) -> [String: Any]? {
        func number(at offset: Int, bigEndian: Bool = false) -> Int? {
            guard offset >= 0, offset <= data.count - 4 else { return nil }
            let bytes = (0..<4).map { Int(data[data.startIndex + offset + $0]) }
            return (bigEndian ? bytes : bytes.reversed()).reduce(0) { $0 << 8 | $1 }
        }
        guard number(at: 0) == 0xFEED_FACF, let commandCount = number(at: 16) else { return nil }
        var command = 32
        var signature: Int?
        for _ in 0..<commandCount {
            guard let kind = number(at: command), let size = number(at: command + 4), size >= 8 else { return nil }
            if kind == 0x1D { // LC_CODE_SIGNATURE
                signature = number(at: command + 8)
                break
            }
            command += size
        }
        guard let signature, number(at: signature, bigEndian: true) == 0xFADE_0CC0,
              let blobCount = number(at: signature + 8, bigEndian: true) else { return nil }
        for index in 0..<blobCount {
            let entry = signature + 12 + index * 8
            guard let slot = number(at: entry, bigEndian: true),
                  let offset = number(at: entry + 4, bigEndian: true) else { return nil }
            guard slot == 5 else { continue } // CSSLOT_ENTITLEMENTS
            let blob = signature + offset
            guard number(at: blob, bigEndian: true) == 0xFADE_7171,
                  let length = number(at: blob + 4, bigEndian: true),
                  length >= 8, length <= data.count - blob else { return nil }
            return propertyList(Data(data[(data.startIndex + blob + 8)..<(data.startIndex + blob + length)]))
        }
        return [:]
    }
}
