import BellCore
import BellSupport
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

    /// Writes the final text and ends streaming. False when the final text did not go in,
    /// so the caller can answer another way.
    func finish(_ text: String, summary: String) async -> Bool {
        pending = nil
        await pusher?.value
        var wrote = await update(text)
        if !wrote {
            // Most often a rate limit: one more try before the caller sends the whole card.
            try? await Task.sleep(for: .seconds(1))
            wrote = await update(text)
        }
        sequence += 1
        do {
            try await client.stopStreaming(card: cardID, summary: summary, sequence: sequence)
        } catch {
            log.warning("streaming card \(cardID) did not stop: \(FeishuChannel.describe(error))")
        }
        // Stopped or not, a card without the final text is not the answer.
        return wrote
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

/// A small-talk reply that is sent only once there is something to show: the first text
/// opens a `StreamingCard` with it, later text updates it. A question a tool answers with
/// its own card, such as a requirement draft, leaves no empty reply behind. Without a card
/// (no `cardkit:card:write`, say) `finish` says so and the caller replies in one piece.
@MainActor
final class AnswerCard {
    private let client: FeishuClient
    private let messageID: String
    private var opening: Task<StreamingCard?, Never>?
    private var card: StreamingCard?
    private var latest = ""
    private var finished = false
    private let log = AppLog("feishu")

    init(client: FeishuClient, replyingTo messageID: String) {
        self.client = client
        self.messageID = messageID
    }

    /// Whether a card was asked for, whether or not Feishu made it.
    var isOpen: Bool { opening != nil }

    /// The whole text so far.
    func show(_ text: String) {
        latest = text
        if let card {
            card.show(text)
            return
        }
        // Blank text before a tool call is nothing to show yet.
        guard opening == nil, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let opening = Task { [client, messageID, log] () -> StreamingCard? in
            do {
                return try await StreamingCard.open(client: client, replyingTo: messageID, placeholder: text)
            } catch {
                log.warning("no streaming card (\(FeishuChannel.describe(error))); answering in one piece")
                return nil
            }
        }
        self.opening = opening
        Task {
            guard let card = await opening.value, !finished else { return }
            self.card = card
            if latest != text { card.show(latest) }
        }
    }

    /// Writes the final text and ends streaming. False when no card got it: none was
    /// opened, Feishu refused it, or took neither the text nor the end.
    func finish(_ text: String, summary: String) async -> Bool {
        finished = true
        guard let card = await opening?.value else { return false }
        return await card.finish(text, summary: summary)
    }
}
