import Foundation

/// Something a session waits for: a permission, an answer, a decision on its
/// plan. Nothing happens in the session until the owner decides, or the tool
/// withdraws it.
public struct SessionRequest: Identifiable, Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case permission(PermissionAsk)
        case questions([SessionQuestion])
        /// Markdown.
        case plan(String)
        /// A server asks the owner to open a page, for example to sign in.
        case link(message: String, address: String)
        case form(message: String, fields: [SessionFormField])
    }
    public let id: String
    /// The agent or server that asks, when it is not the session itself.
    public var asker: String?
    public var content: Content
    public var askedAt: Date
    /// The step in the timeline this belongs to.
    public var stepID: String?

    public init(id: String, asker: String? = nil, content: Content, askedAt: Date = Date(), stepID: String? = nil) {
        self.id = id; self.asker = asker; self.content = content; self.askedAt = askedAt; self.stepID = stepID
    }

    /// Why the session waits, in a few words.
    public var summary: String {
        switch content {
        case .permission: "Asks for permission"
        case let .questions(questions): questions.count == 1 ? "Asks you a question" : "Asks you \(questions.count) questions"
        case .plan: "Wants you to approve its plan"
        case .link: "Asks you to open a page"
        case .form: "Asks for details"
        }
    }
}

/// What the owner must know before allowing one action. Everything here comes
/// from the request itself; nothing is cut or left out of `input`.
public struct PermissionAsk: Equatable, Sendable {
    public var kind: TimelineStep.Kind
    public var tool: String
    /// The command, file, address, or access asked for.
    public var subject: String
    public var folder: String?
    /// The tool's own words about it. Never verified.
    public var note: String?
    /// Why the tool asks instead of going ahead.
    public var reason: String?
    /// What is wider than usual about it, in plain words.
    public var warnings: [String]
    public var changes: [FileChange]
    /// Ways to not be asked again, as the tool offers them.
    public var standing: [StandingPermission]
    /// The complete request.
    public var input: RuntimeJSON
    /// The tool wants this one read before it is allowed, so no single key
    /// may allow it.
    public var needsCare: Bool

    public init(kind: TimelineStep.Kind, tool: String, subject: String, folder: String? = nil, note: String? = nil,
                reason: String? = nil, warnings: [String] = [], changes: [FileChange] = [],
                standing: [StandingPermission] = [], input: RuntimeJSON = .null, needsCare: Bool = false) {
        self.kind = kind; self.tool = tool; self.subject = subject; self.folder = folder; self.note = note
        self.reason = reason; self.warnings = warnings; self.changes = changes; self.standing = standing; self.input = input
        self.needsCare = needsCare
    }

    /// The complete request to read, with characters that do not show, or
    /// that change the order of text, written out.
    public var fullRequest: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(input) else { return "The request could not be shown." }
        return ApprovalDisplay.visible(String(decoding: data, as: UTF8.self)).text
    }

    /// The tool names no command, file, or address. Then the owner reads the
    /// request itself, and neither a key nor a lasting yes is offered.
    public var isUnclear: Bool {
        ![.agent, .question, .other].contains(kind) && changes.isEmpty && subject.allSatisfy(\.isWhitespace)
    }

    /// Whether the request holds characters that do not show.
    public var hidesCharacters: Bool {
        ApprovalDisplay.visible(subject).hadHidden || ApprovalDisplay.visible((try? input.encodedString()) ?? "").hadHidden
    }

    /// One key is enough only where the tool itself allows a quick yes, and
    /// where what it asks for can be read at a glance.
    public var takesOneKey: Bool { !needsCare && !hidesCharacters && !isUnclear }
}

/// "Allow, and do not ask again for …", with exactly what that covers.
public struct StandingPermission: Equatable, Sendable, Identifiable {
    public var id: String
    public var label: String
    /// Passed back to the tool as it was offered.
    var payload: RuntimeJSON
    public init(id: String, label: String, payload: RuntimeJSON) { self.id = id; self.label = label; self.payload = payload }
}

public struct SessionQuestion: Equatable, Sendable, Identifiable {
    public struct Option: Equatable, Sendable, Identifiable {
        public var label: String
        public var detail: String
        /// More to look at before choosing, such as a sketch or code.
        public var preview: String?
        public var id: String { label }
        public init(label: String, detail: String = "", preview: String? = nil) {
            self.label = label; self.detail = detail; self.preview = preview
        }
    }
    public var id: String
    public var heading: String
    public var text: String
    public var options: [Option]
    public var allowsSeveral: Bool
    public var allowsOwnText: Bool
    public var isSecret: Bool
    public init(id: String, heading: String = "", text: String, options: [Option] = [], allowsSeveral: Bool = false,
                allowsOwnText: Bool = true, isSecret: Bool = false) {
        self.id = id; self.heading = heading; self.text = text; self.options = options
        self.allowsSeveral = allowsSeveral; self.allowsOwnText = allowsOwnText; self.isSecret = isSecret
    }
}

public struct SessionFormField: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable { case text, number, truth, choice([String]) }
    public var id: String
    public var label: String
    public var detail: String
    public var kind: Kind
    public var isRequired: Bool
    public init(id: String, label: String, detail: String = "", kind: Kind = .text, isRequired: Bool = false) {
        self.id = id; self.label = label; self.detail = detail; self.kind = kind; self.isRequired = isRequired
    }

    /// The fields of the flat object schema servers use for forms.
    static func fields(of schema: RuntimeJSON) -> [SessionFormField] {
        guard let properties = schema["properties"].objectValue else { return [] }
        let required = Set((schema["required"].arrayValue ?? []).compactMap(\.stringValue))
        return properties.sorted { $0.key < $1.key }.map { name, field in
            let options = field["enum"].arrayValue?.compactMap(\.stringValue)
                ?? field["oneOf"].arrayValue?.compactMap { $0["const"].stringValue }
            let kind: Kind = if let options, !options.isEmpty { .choice(options) } else {
                switch field["type"].stringValue {
                case "boolean": .truth
                case "number", "integer": .number
                default: .text
                }
            }
            return SessionFormField(id: name, label: field["title"].stringValue ?? name,
                detail: field["description"].stringValue ?? "", kind: kind, isRequired: required.contains(name))
        }
    }
}

/// The owner's decision on a request.
public enum SessionAnswer: Equatable, Sendable {
    case allow
    /// Allows it and accepts one of the offered standing permissions.
    case allowAlways(StandingPermission)
    /// The message reaches the tool, so it can go on differently.
    case deny(message: String)
    /// By question ID: the chosen labels, or the owner's own words.
    case answers([String: [String]])
    /// Work starts, with this much freedom.
    case startPlan(PermissionLevel)
    case keepPlanning(message: String)
    case submit([String: RuntimeJSON])
    /// For a page or a form: the owner opened it, or will not.
    case opened
    case dismiss
}
