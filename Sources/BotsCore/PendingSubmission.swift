import Foundation

/// Written before a prompt leaves the device. Survives a crash between send and acknowledgement.
public struct PendingSubmission: Codable, Equatable, Sendable {
    public var text: String
    public var previousMessageIDs: Set<String>
    public var previousMatchingUserCount: Int?
    public var afterRowID: String?
    public var draft: String?
    public var attachmentIDs: Set<UUID>
    public var submissionID: String?
    public var modelOverride: ModelRoute?
    public var sessionKey: String?
    public var replayCursor: ReplayCursor?
    public init(text: String, previousMessageIDs: Set<String>, previousMatchingUserCount: Int = 0, draft: String? = nil, attachmentIDs: Set<UUID> = [], afterRowID: String? = nil, submissionID: String? = nil, modelOverride: ModelRoute? = nil, sessionKey: String? = nil, replayCursor: ReplayCursor? = nil) {
        self.text = text; self.previousMessageIDs = previousMessageIDs; self.previousMatchingUserCount = previousMatchingUserCount
        self.draft = draft; self.attachmentIDs = attachmentIDs
        self.afterRowID = afterRowID
        self.submissionID = submissionID; self.modelOverride = modelOverride; self.sessionKey = sessionKey
        self.replayCursor = replayCursor
    }
    private enum CodingKeys: String, CodingKey { case text, previousMessageIDs, previousMatchingUserCount, draft, attachmentIDs, afterRowID, submissionID, modelOverride, sessionKey, replayCursor }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        text = try values.decode(String.self, forKey: .text)
        previousMessageIDs = try values.decode(Set<String>.self, forKey: .previousMessageIDs)
        previousMatchingUserCount = try values.decodeIfPresent(Int.self, forKey: .previousMatchingUserCount)
        afterRowID = try values.decodeIfPresent(String.self, forKey: .afterRowID)
        if afterRowID == nil {
            // Earlier native caches encoded SQLite row IDs as "123.0". Their
            // greatest saved row is a conservative delivery boundary, even
            // when old matching prompts have left the new bounded tail.
            afterRowID = previousMessageIDs.compactMap { id -> Int64? in
                let digits = id.hasSuffix(".0") ? String(id.dropLast(2)) : id
                guard let row = Int64(digits), row > 0 else { return nil }
                return row
            }.max().map(String.init)
        }
        if let row = afterRowID, Int64(row).map({ $0 >= 0 }) != true {
            throw DecodingError.dataCorruptedError(forKey: .afterRowID, in: values, debugDescription: "Invalid durable row boundary")
        }
        if let count = previousMatchingUserCount, count < 0 {
            throw DecodingError.dataCorruptedError(forKey: .previousMatchingUserCount, in: values, debugDescription: "Invalid prior message count")
        }
        draft = try values.decodeIfPresent(String.self, forKey: .draft)
        attachmentIDs = try values.decodeIfPresent(Set<UUID>.self, forKey: .attachmentIDs) ?? []
        submissionID = try values.decodeIfPresent(String.self, forKey: .submissionID)
        modelOverride = try values.decodeIfPresent(ModelRoute.self, forKey: .modelOverride)
        sessionKey = try values.decodeIfPresent(String.self, forKey: .sessionKey)
        replayCursor = try values.decodeIfPresent(ReplayCursor.self, forKey: .replayCursor)
        if let replayCursor, replayCursor.epoch.isEmpty || replayCursor.sequence < 0 {
            throw DecodingError.dataCorruptedError(forKey: .replayCursor, in: values, debugDescription: "Invalid replay cursor")
        }
    }
    public func isConfirmed(in messages: [ChatMessage]) -> Bool {
        // Text alone cannot confirm which model was requested. New override
        // journals are reconciled using server admission identity instead.
        guard modelOverride == nil else { return false }
        let matches = messages.filter { $0.role == "user" && $0.text == text }
        if let row = afterRowID {
            guard let boundary = Int64(row), boundary >= 0 else { return false }
            return matches.contains { !previousMessageIDs.contains($0.id) && (Int64($0.id).map { $0 > boundary } ?? false) }
        }
        // Earlier optimistic rows acquire different IDs on authoritative
        // resume. A new ID alone cannot prove a repeated prompt was received.
        // Legacy journals lack that baseline. Preserve them as uncertain
        // rather than guessing that an older matching row is this send.
        guard let count = previousMatchingUserCount, matches.count > count else { return false }
        return matches.contains { !previousMessageIDs.contains($0.id) }
    }
}
