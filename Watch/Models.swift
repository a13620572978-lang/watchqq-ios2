import Foundation

/// OneBot 返回的 JSON 值：键里既有字符串也有数字，直接字典解码会炸，所以自己包一层。
enum JSONAny: Codable, Hashable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([JSONAny])
    case object([String: JSONAny])
    case null

    init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        if single.decodeNil() {
            self = .null
        } else if let value = try? single.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? single.decode(Double.self) {
            self = .number(value)
        } else if let value = try? single.decode(String.self) {
            self = .string(value)
        } else if let value = try? single.decode([JSONAny].self) {
            self = .array(value)
        } else if let value = try? single.decode([String: JSONAny].self) {
            self = .object(value)
        } else {
            self = .null
        }
    }

    func encode(to encoder: Encoder) throws {
        var single = encoder.singleValueContainer()
        switch self {
        case .string(let value): try single.encode(value)
        case .number(let value): try single.encode(value)
        case .bool(let value): try single.encode(value)
        case .array(let value): try single.encode(value)
        case .object(let value): try single.encode(value)
        case .null: try single.encodeNil()
        }
    }

    var stringValue: String? {
        switch self {
        case .string(let value): return value
        case .number(let value):
            return value == value.rounded() ? String(Int(value)) : String(value)
        case .bool(let value): return value ? "true" : "false"
        default: return nil
        }
    }

    var arrayValue: [JSONAny]? {
        if case .array(let items) = self { return items }
        return nil
    }

    subscript(key: String) -> JSONAny? {
        if case .object(let dict) = self { return dict[key] }
        return nil
    }

    var intValue: Int? {
        switch self {
        case .number(let value): return Int(value)
        case .string(let value): return Int(value)
        default: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .number(let value): return value
        case .string(let value): return Double(value)
        default: return nil
        }
    }

    static func str(_ value: String) -> JSONAny { .string(value) }
    static func num(_ value: Int) -> JSONAny { .number(Double(value)) }
    static func num(_ value: Double) -> JSONAny { .number(value) }
}

struct Segment: Codable, Hashable, Sendable {
    var type: String
    var data: [String: JSONAny]

    enum CodingKeys: String, CodingKey { case type, data }

    init(type: String, data: [String: JSONAny] = [:]) {
        self.type = type
        self.data = data
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = (try? container.decode(String.self, forKey: .type)) ?? "unknown"
        data = (try? container.decode([String: JSONAny].self, forKey: .data)) ?? [:]
    }

    func text(_ key: String) -> String? { data[key]?.stringValue }
    func int(_ key: String) -> Int? { data[key]?.intValue }

    var textBody: String? { type == "text" ? text("text") : nil }
    var imageURL: URL? {
        guard type == "image" else { return nil }
        if let raw = text("url"), let url = URL(string: raw) { return url }
        return nil
    }
    var imageFile: String? { type == "image" ? text("file") : nil }
    var recordURL: URL? {
        guard type == "record" else { return nil }
        if let raw = text("url"), let url = URL(string: raw) { return url }
        return nil
    }
    var videoURL: URL? {
        guard type == "video" else { return nil }
        if let raw = text("url"), let url = URL(string: raw) { return url }
        return nil
    }
    var faceID: Int? { type == "face" ? int("id") : nil }
    var atTarget: String? { type == "at" ? text("qq") : nil }
}

struct GroupMember: Identifiable, Hashable, Sendable {
    var id: String          // "\(kind)-\(peerId)-\(userId)"
    var userId: Int
    var name: String
    var card: String
    var display: String { card.isEmpty ? name : card }
}

struct ChatTarget: Identifiable, Hashable, Sendable {
    enum Kind: String, Hashable, Sendable { case group, friend }

    var kind: Kind
    var peerId: Int
    var name: String
    var detail: String

    var id: String { "\(kind.rawValue)-\(peerId)" }

    var isGroup: Bool { kind == .group }

    /// QQ 头像：群用 p.qlogo.cn/gh，好友用 q1.qlogo.cn
    var avatarURL: URL? {
        isGroup
            ? URL(string: "https://p.qlogo.cn/gh/\(peerId)/\(peerId)/100")
            : URL(string: "https://q1.qlogo.cn/g?b=qq&nk=\(peerId)&s=100")
    }
}

struct ChatMessage: Identifiable, Hashable, Sendable {
    var id: Int
    var seq: Int
    var timestamp: Date
    var senderId: Int
    var senderName: String
    var segments: [Segment]
    var isSelf: Bool

    var previewText: String {
        for segment in segments {
            switch segment.type {
            case "text":
                if let text = segment.textBody, !text.isEmpty { return text }
            case "image": return "[图片]"
            case "record": return "[语音]"
            case "video": return "[视频]"
            case "face": return "[表情]"
            case "at":
                if let qq = segment.atTarget { return "@\(qq == "all" ? "全体" : qq)" }
            default: break
            }
        }
        return "[消息]"
    }
}

struct LoginInfo: Codable, Sendable {
    var user_id: Int
    var nickname: String
}

struct GroupInfo: Codable, Sendable {
    var group_id: Int
    var group_name: String
    var member_count: Int?
}

struct FriendInfo: Codable, Sendable {
    var user_id: Int
    var nickname: String?
    var remark: String?
}

struct HistoryPayload: Codable, Sendable {
    var messages: [RawMessage]
}

/// 网关直接吐出来的消息结构，字段和事件里的 message 一样。
struct RawMessage: Codable, Sendable {
    var message_id: Int?
    var real_id: Int?
    var message_seq: Int?
    var time: Int?
    var user_id: Int?
    var group_id: Int?
    var message_type: String?
    var sender: Sender?
    var message: [Segment]?
    var raw_message: String?

    struct Sender: Codable, Sendable {
        var user_id: Int?
        var nickname: String?
        var card: String?
    }
}

extension RawMessage {
    func toChatMessage(selfId: Int) -> ChatMessage? {
        let id = message_id ?? real_id ?? 0
        guard id != 0 else { return nil }
        let senderId = sender?.user_id ?? user_id ?? 0
        let name = (sender?.card?.isEmpty == false ? sender?.card : sender?.nickname) ?? "未知"
        let date = Date(timeIntervalSince1970: TimeInterval(time ?? 0))
        return ChatMessage(
            id: id,
            seq: message_seq ?? id,
            timestamp: date,
            senderId: senderId,
            senderName: name,
            segments: message ?? [],
            isSelf: senderId == selfId
        )
    }
}
