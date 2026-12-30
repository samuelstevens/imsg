import Foundation
import IMsgCore

extension RPCServer {
  func handleChatsList(id: Any?, params: [String: Any]) async throws {
    let params = try RPCParameters(
      params,
      method: "chats.list",
      supportedKeys: ["limit", "unread_only", "unreadOnly"]
    )
    let limit = try params.integer("limit") ?? 20
    guard limit > 0 else {
      throw RPCError.invalidParams("limit must be a positive integer")
    }
    let unreadOnly = try params.boolean("unread_only", aliases: ["unreadOnly"]) ?? false
    let database = try await databaseResources.require()
    let store = database.store
    guard !unreadOnly || store.supportsUnreadState else {
      throw RPCError.invalidParams(
        "unread_only is unavailable because this Messages database has no read-state column")
    }
    let chats = try store.listChats(limit: limit, unreadOnly: unreadOnly)
    let payloads = try chatPayloads(for: chats, store: store, contacts: contactResolver)
      .map { try $0.asDictionary() }

    respond(id: id, result: ["chats": payloads])
  }

  func handleChatsGet(id: Any?, params: [String: Any]) async throws {
    let params = try RPCParameters(params, method: "chats.get", supportedKeys: ["chat_id"])
    guard let chatID = try params.int64("chat_id") else {
      throw RPCError.invalidParams("chat_id is required")
    }
    guard chatID > 0 else {
      throw RPCError.invalidParams("chat_id must be a positive integer")
    }
    let store = try await databaseResources.require().store
    guard let info = try store.chatInfo(chatID: chatID) else {
      throw IMsgError.chatNotFound(chatID: chatID)
    }
    let participants = try store.participants(chatID: chatID)
    respond(
      id: id, result: try GroupPayload(chatInfo: info, participants: participants).asDictionary())
  }

  func handleAttachmentsRead(id: Any?, params: [String: Any]) async throws {
    let params = try RPCParameters(
      params, method: "attachments.read", supportedKeys: ["message_id", "index"])
    guard let messageID = try params.int64("message_id"), messageID > 0 else {
      throw RPCError.invalidParams("message_id must be a positive integer")
    }
    guard let index = try params.integer("index"), index >= 0 else {
      throw RPCError.invalidParams("index must be a non-negative integer")
    }
    let store = try await databaseResources.require().store
    let attachments = try store.attachments(for: messageID)
    guard attachments.indices.contains(index) else {
      throw RPCError.invalidParams("Attachment not found for this message and index")
    }
    let attachment = attachments[index]
    let data: Data
    do {
      data = try store.readAttachment(attachment, maxBytes: 16 * 1024 * 1024)
    } catch CocoaError.fileReadTooLarge {
      throw RPCError.internalError("Attachment exceeds 16 MiB")
    } catch {
      throw RPCError.internalError("Attachment unavailable")
    }
    respond(
      id: id,
      result: [
        "mime_type": attachment.mimeType,
        "total_bytes": data.count,
        "data_base64": data.base64EncodedString(),
      ])
  }

  func handleMessagesHistory(id: Any?, params: [String: Any]) async throws {
    let params = try RPCParameters(
      params,
      method: "messages.history",
      supportedKeys: [
        "chat_id", "limit", "participants", "start", "end", "attachments",
        "convert_attachments", "include_edit_history",
      ]
    )
    guard let chatID = try params.int64("chat_id") else {
      throw RPCError.invalidParams("chat_id is required")
    }
    guard chatID > 0 else {
      throw RPCError.invalidParams("chat_id must be a positive integer")
    }
    let limit = try params.integer("limit") ?? 50
    guard limit > 0 else {
      throw RPCError.invalidParams("limit must be a positive integer")
    }
    let participants = try params.stringArray("participants") ?? []
    let startISO = try params.string("start")
    let endISO = try params.string("end")
    let options = try RPCMessageOptions(params, readOnly: readOnly)
    let database = try await databaseResources.require()
    let store = database.store
    let filter = try MessageFilter.fromISO(
      participants: participants,
      startISO: startISO,
      endISO: endISO
    )
    let filtered = try store.messages(chatID: chatID, limit: limit, filter: filter)
    let payloads = try options.payloads(for: filtered, store: store, contacts: contactResolver)
    respond(id: id, result: ["messages": payloads])
  }

}
