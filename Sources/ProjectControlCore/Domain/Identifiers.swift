import Foundation

public protocol ProjectControlIdentifier:
    RawRepresentable, Codable, Hashable, Sendable, Comparable
where RawValue == String {}

public extension ProjectControlIdentifier {
    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct ProjectID: ProjectControlIdentifier, Identifiable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }

    public var id: String { rawValue }
}

public struct WorkspaceID: ProjectControlIdentifier, Identifiable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }

    public var id: String { rawValue }
}

public struct SessionID: ProjectControlIdentifier, Identifiable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }

    public var id: String { rawValue }
}

public struct SourceID: ProjectControlIdentifier, Identifiable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }

    public var id: String { rawValue }
}

public struct ObservationID: ProjectControlIdentifier, Identifiable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }

    public var id: String { rawValue }
}

public struct EvidenceID: ProjectControlIdentifier, Identifiable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }

    public var id: String { rawValue }
}

public struct AttentionItemID: ProjectControlIdentifier, Identifiable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }

    public var id: String { rawValue }
}

public struct ScanID: ProjectControlIdentifier, Identifiable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }

    public var id: String { rawValue }
}

public struct IdentityIssueID: ProjectControlIdentifier, Identifiable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }

    public var id: String { rawValue }
}

public struct IdentityAliasID: ProjectControlIdentifier, Identifiable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }

    public var id: String { rawValue }
}
