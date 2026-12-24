import Foundation

/// A JSON value carried by the app endpoint and the agent handlers.
public enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
}

extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "not a JSON value"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .number(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }
}

public extension JSONValue {
    subscript(key: String) -> JSONValue? {
        guard case .object(let object) = self else { return nil }
        return object[key]
    }

    var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    var boolValue: Bool? {
        guard case .bool(let value) = self else { return nil }
        return value
    }

    var numberValue: Double? {
        guard case .number(let value) = self else { return nil }
        return value
    }

    var arrayValue: [JSONValue]? {
        guard case .array(let value) = self else { return nil }
        return value
    }

    var objectValue: [String: JSONValue]? {
        guard case .object(let value) = self else { return nil }
        return value
    }
}

/// How an agent action affects the person's state. The consent gate uses the
/// same classes for app calls and MCP tools.
public enum AgentEffect: String, Sendable {
    case read
    case readContent
    case view
    case change
    case input
    case destructive
    case needsPerson
}

/// Who called a handler and where they are.
public struct AgentCallContext: Sendable {
    public let clientKind: String
    public let agentName: String?
    public let pane: String?

    public init(clientKind: String = "cli", agentName: String? = nil, pane: String? = nil) {
        self.clientKind = clientKind
        self.agentName = agentName
        self.pane = pane
    }
}

/// One app endpoint method.
@MainActor
public protocol AgentHandler {
    var method: String { get }
    var effect: AgentEffect { get }
    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue
}

/// A handler failure in the protocol's shape. The endpoint maps `code` and
/// `message` to the response frame.
public struct AgentError: Error, Sendable, Equatable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

/// The table of app endpoint handlers. Methods are registered once at launch
/// and looked up off the main thread; only the handler body hops to the main
/// actor.
@MainActor
public final class AgentRouter {
    public static let shared: AgentRouter = {
        let router = AgentRouter()
        AgentHandlers.registerAll(router)
        return router
    }()

    private var handlers: [String: any AgentHandler] = [:]

    public init() {}

    public func register(_ handler: any AgentHandler) {
        handlers[handler.method] = handler
    }

    public func handles(_ method: String) -> Bool {
        handlers[method] != nil
    }

    public func handle(
        method: String,
        params: JSONValue,
        context: AgentCallContext
    ) async -> Result<JSONValue, AgentError> {
        guard let handler = handlers[method] else {
            return .failure(
                AgentError(code: "unknown_method", message: "unknown method \"\(method)\"")
            )
        }
        do {
            return .success(try await handler.handle(params, context))
        } catch let error as AgentError {
            return .failure(error)
        } catch {
            return .failure(AgentError(code: "internal", message: "the handler failed"))
        }
    }
}

/// One line per task, in task order. Each registration file lives in the
/// folder that task owns; see `docs/agent-native-push.md` (Skeleton map).
@MainActor
public enum AgentHandlers {
    public static func registerAll(_ router: AgentRouter) {
        AgentEndpointHandlers.register(into: router)
        ActionCatalogHandlers.register(into: router)
        ConfigSchemaHandlers.register(into: router)
        SetupHandlers.register(into: router)
        ConsentHandlers.register(into: router)
        ExtrasHandlers.register(into: router)
        BrowserRecordsHandlers.register(into: router)
    }
}
