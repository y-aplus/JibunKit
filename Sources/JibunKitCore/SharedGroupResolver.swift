import Foundation

public enum SharedGroupResolutionError: Error, Equatable, Sendable {
    case missingLogicalIdentifier
    case invalidSignedGroups
    case noMatchingSignedGroup(logicalIdentifier: String)
    case multipleMatchingSignedGroups(logicalIdentifier: String, matches: [String])
    case unavailableUserDefaultsSuite(identifier: String)
}

public struct SharedGroupResolver: Sendable {
    public static let logicalGroupInfoKey = "JibunKitAppGroup"
    public static let signedGroupsInfoKey = "ALTAppGroups"

    private let signedGroup: @Sendable (String) -> String?

    public init() {
        signedGroup = { SignedSharedGroup.current.group(for: $0) }
    }

    init(signedGroup: @escaping @Sendable (String) -> String?) {
        self.signedGroup = signedGroup
    }

    public func resolve(infoDictionary: [String: Any]) throws -> String {
        guard
            let logicalIdentifier = infoDictionary[Self.logicalGroupInfoKey] as? String,
            !logicalIdentifier.isEmpty
        else {
            throw SharedGroupResolutionError.missingLogicalIdentifier
        }

        // SideStore 0.7 no longer records the signed name in Info.plist, so it
        // comes from this bundle's own signature.
        guard let signedGroupsValue = infoDictionary[Self.signedGroupsInfoKey] else {
            return signedGroup(logicalIdentifier) ?? logicalIdentifier
        }
        guard let signedGroups = signedGroupsValue as? [String] else {
            throw SharedGroupResolutionError.invalidSignedGroups
        }

        let signedIdentifierPrefix = logicalIdentifier + "."
        let matches = signedGroups
            .filter {
                $0 == logicalIdentifier || $0.hasPrefix(signedIdentifierPrefix)
            }
            .sorted()

        switch matches.count {
        case 1:
            return matches[0]
        case 0:
            throw SharedGroupResolutionError.noMatchingSignedGroup(
                logicalIdentifier: logicalIdentifier
            )
        default:
            throw SharedGroupResolutionError.multipleMatchingSignedGroups(
                logicalIdentifier: logicalIdentifier,
                matches: matches
            )
        }
    }
}
