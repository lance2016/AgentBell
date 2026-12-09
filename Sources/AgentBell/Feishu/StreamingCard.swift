import BellCore
import Foundation

/// A reply card whose text is written as the model answers: a card entity in streaming
/// mode, sent under the message, then updated with the whole text so far. Updates are
/// spaced out, since Feishu limits how often one card may change; the latest text always
/// wins, and `finish` writes the last one and ends streaming.
@MainActor
final class StreamingCard {
    static let element = "answer"
    /// Shortest gap between two updates.
    static let gap: Duration = .milliseconds(300)

    private let client: FeishuClient
    let cardID: String
    /// The reply's message id.
    let messageID: String
    private var sequence = 0
    private var pending: String?
    private var shown = ""
    private var pusher: Task<Void, Never>?
    private var failure: String?
    private let log = AppLog("feishu")

    private init(client: FeishuClient, cardID: String, messageID: String) {
        self.client = client
        self.cardID = cardID
        self.messageID = messageID
    }

    /// Creates the card with a placeholder and sends it under `messageID`. Throws when
    /// Feishu refuses, such as without the `cardkit:card:write` permission.
    static func open(client: FeishuClient, replyingTo messageID: String, placeholder: String) async throws -> StreamingCard {
        let card = FeishuCard(title: "", tone: .grey, blocks: [placeholder], streamingElement: element)
        let id = try await client.createCard(card)
        let reply = try await client.reply(.cardEntity(id), to: messageID)
        return StreamingCard(client: client, cardID: id, messageID: reply)
    }

    /// The whole text so far. Cheap: it only notes the text, and the pusher sends it.
    func show(_ text: String) {
        pending = text
        guard pusher == nil else { return }
        pusher = Task { await push() }
    }

    /// Writes the final text and ends streaming. False when Feishu took neither, so the
    /// caller can answer another way.
    func finish(_ text: String, summary: String) async -> Bool {
        pending = nil
        await pusher?.value
        let wrote = await update(text)
        sequence += 1
        do {
            try await client.stopStreaming(card: cardID, summary: summary, sequence: sequence)
            return true
        } catch {
            log.warning("streaming card \(cardID) did not stop: \(FeishuChannel.describe(error))")
            return wrote
        }
    }

    private func push() async {
        while let next = pending {
            pending = nil
            if next != shown { _ = await update(next) }
            try? await Task.sleep(for: Self.gap)
        }
        pusher = nil
    }

    private func update(_ text: String) async -> Bool {
        sequence += 1
        do {
            try await client.updateText(card: cardID, element: Self.element, content: text, sequence: sequence)
            shown = text
            return true
        } catch {
            let reason = FeishuChannel.describe(error)
            // Once is enough: a refused card refuses every update.
            if failure == nil { log.warning("streaming card \(cardID) update failed: \(reason)") }
            failure = reason
            return false
        }
    }
}
