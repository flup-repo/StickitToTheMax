import Foundation

// MARK: - Generic JSON Value (for MCP JSON-RPC 2.0 & IPC payloads)

public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let boolVal = try? container.decode(Bool.self) {
            self = .bool(boolVal)
        } else if let intVal = try? container.decode(Int.self) {
            self = .int(intVal)
        } else if let doubleVal = try? container.decode(Double.self) {
            self = .double(doubleVal)
        } else if let stringVal = try? container.decode(String.self) {
            self = .string(stringVal)
        } else if let arrayVal = try? container.decode([JSONValue].self) {
            self = .array(arrayVal)
        } else if let objectVal = try? container.decode([String: JSONValue].self) {
            self = .object(objectVal)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let v):
            try container.encode(v)
        case .int(let v):
            try container.encode(v)
        case .double(let v):
            try container.encode(v)
        case .string(let v):
            try container.encode(v)
        case .array(let v):
            try container.encode(v)
        case .object(let v):
            try container.encode(v)
        }
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var intValue: Int? {
        switch self {
        case .int(let i): return i
        case .double(let d): return Int(d)
        default: return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let d): return d
        case .int(let i): return Double(i)
        default: return nil
        }
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let dict) = self {
            return dict[key]
        }
        return nil
    }

    public static func fromEncodable<T: Encodable>(_ value: T) throws -> JSONValue {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(value)
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let data = try JSONEncoder().encode(self)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }

    public func prettyJSONString() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }
}

// MARK: - IPC Request / Response Envelope

public struct AgentRequest: Codable, Sendable {
    public let command: String
    public let params: [String: JSONValue]

    public init(command: String, params: [String: JSONValue] = [:]) {
        self.command = command
        self.params = params
    }
}

public struct AgentResponse: Codable, Sendable {
    public let ok: Bool
    public let result: JSONValue?
    public let error: String?
    public let mode: String?

    public static func success(_ value: JSONValue, mode: String? = nil) -> AgentResponse {
        AgentResponse(ok: true, result: value, error: nil, mode: mode)
    }

    public static func failure(_ message: String, mode: String? = nil) -> AgentResponse {
        AgentResponse(ok: false, result: nil, error: message, mode: mode)
    }
}

// MARK: - Workspace Snapshot & DTOs

public struct CanvasInfo: Codable, Equatable, Sendable {
    public let referenceCanvasFrame: StickyFrame?
    public let screenFrames: [StickyFrame]
    public let visibleScreenFrames: [StickyFrame]
    public let displayScale: Double
    public let isDisplayScaleIdentity: Bool
    public let stickiesVisible: Bool
    public let isLiveApp: Bool
}

public struct DrawingInfo: Codable, Equatable, Sendable {
    public let id: UUID
    public let color: PenColor
    public let lineWidth: Double
    public let pointCount: Int
    public let boundingBox: StickyFrame?
    public let points: [DrawingPoint]?

    public init(stroke: DrawingStroke, includePoints: Bool) {
        self.id = stroke.id
        self.color = stroke.color
        self.lineWidth = stroke.lineWidth
        self.pointCount = stroke.points.count
        self.boundingBox = stroke.boundingBox.map { StickyFrame(rect: $0) }
        self.points = includePoints ? stroke.points : nil
    }
}

public struct WorkspaceSnapshot: Codable, Equatable, Sendable {
    public let canvas: CanvasInfo
    public let stickies: [StickyNote]
    public let drawingCount: Int
    public let drawings: [DrawingInfo]?
}

// MARK: - Command Parameter Models

public struct ListStickiesFilter: Sendable {
    public var color: StickyColor?
    public var isDone: Bool?
    public var query: String?
    public var isImage: Bool?

    public init(color: StickyColor? = nil, isDone: Bool? = nil, query: String? = nil, isImage: Bool? = nil) {
        self.color = color
        self.isDone = isDone
        self.query = query
        self.isImage = isImage
    }
}

public struct CreateStickyParams: Sendable {
    public var title: String
    public var body: String
    public var color: StickyColor
    public var isDone: Bool
    public var fontSize: Double?
    public var frame: StickyFrame?
    public var nearID: UUID?

    public init(
        title: String = "",
        body: String = "",
        color: StickyColor = .yellow,
        isDone: Bool = false,
        fontSize: Double? = nil,
        frame: StickyFrame? = nil,
        nearID: UUID? = nil
    ) {
        self.title = title
        self.body = body
        self.color = color
        self.isDone = isDone
        self.fontSize = fontSize
        self.frame = frame
        self.nearID = nearID
    }
}

public struct CreatePictureStickyParams: Sendable {
    public var imagePath: String
    public var title: String?
    public var color: StickyColor
    public var frame: StickyFrame?

    public init(imagePath: String, title: String? = nil, color: StickyColor = .yellow, frame: StickyFrame? = nil) {
        self.imagePath = imagePath
        self.title = title
        self.color = color
        self.frame = frame
    }
}

public struct UpdateStickyParams: Sendable {
    public var id: UUID
    public var title: String?
    public var body: String?
    public var color: StickyColor?
    public var isDone: Bool?
    public var fontSize: Double?
    public var x: Double?
    public var y: Double?
    public var width: Double?
    public var height: Double?

    public init(
        id: UUID,
        title: String? = nil,
        body: String? = nil,
        color: StickyColor? = nil,
        isDone: Bool? = nil,
        fontSize: Double? = nil,
        x: Double? = nil,
        y: Double? = nil,
        width: Double? = nil,
        height: Double? = nil
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.color = color
        self.isDone = isDone
        self.fontSize = fontSize
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public enum ArrangeMode: String, Codable, CaseIterable, Sendable {
    case grid
    case columnsByColor = "columns_by_color"
    case row
    case column
    case cascade
    case custom
}

public enum ArrangeSortBy: String, Codable, CaseIterable, Sendable {
    case color
    case title
    case createdAt = "created_at"
    case updatedAt = "updated_at"
    case isDone = "is_done"
}

public struct CustomStickyPlacement: Codable, Equatable, Sendable {
    public var id: UUID
    public var x: Double
    public var y: Double
    public var width: Double?
    public var height: Double?

    public init(id: UUID, x: Double, y: Double, width: Double? = nil, height: Double? = nil) {
        self.id = id
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct ArrangeParams: Sendable {
    public var mode: ArrangeMode
    public var ids: [UUID]?
    public var columns: Int?
    public var spacing: Double
    public var padding: Double
    public var sortBy: ArrangeSortBy?
    public var area: StickyFrame?
    public var placements: [CustomStickyPlacement]?

    public init(
        mode: ArrangeMode,
        ids: [UUID]? = nil,
        columns: Int? = nil,
        spacing: Double = 20,
        padding: Double = 40,
        sortBy: ArrangeSortBy? = nil,
        area: StickyFrame? = nil,
        placements: [CustomStickyPlacement]? = nil
    ) {
        self.mode = mode
        self.ids = ids
        self.columns = columns
        self.spacing = spacing
        self.padding = padding
        self.sortBy = sortBy
        self.area = area
        self.placements = placements
    }
}

public struct AddDrawingParams: Sendable {
    public var points: [DrawingPoint]
    public var color: PenColor
    public var lineWidth: Double

    public init(points: [DrawingPoint], color: PenColor = .yellow, lineWidth: Double = DrawingStroke.defaultLineWidth) {
        self.points = points
        self.color = color
        self.lineWidth = lineWidth
    }
}

public enum WorkspaceCommandError: LocalizedError {
    case invalidParameter(String)
    case notFound(String)
    case operationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidParameter(let msg): return msg
        case .notFound(let msg): return msg
        case .operationFailed(let msg): return msg
        }
    }
}
