import Foundation
import SQLite
import Testing

@testable import IMsgCore
@testable import IMsgRPC

@Test
func rpcAttachmentReadUsesHistoryOrderAndActualFileSize() async throws {
  let path = try CommandTestDatabase.makePathWithAttachment()
  let root = URL(fileURLWithPath: path).deletingLastPathComponent()
  defer { try? FileManager.default.removeItem(at: root) }
  let directory = root.appendingPathComponent("Attachments")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  let file = directory.appendingPathComponent("second.png")
  let bytes = Data([0, 1, 2, 255])
  try bytes.write(to: file)
  let db = try Connection(path)
  try db.run(
    """
    INSERT INTO attachment(ROWID, filename, transfer_name, uti, mime_type, total_bytes, is_sticker)
    VALUES (2, ?, 'second.png', 'public.png', 'image/png', 0, 0)
    """, file.path)
  try db.run("INSERT INTO message_attachment_join(message_id, attachment_id) VALUES (1, 2)")
  let output = TestRPCOutput()
  let server = RPCServer(
    store: try MessageStore(path: path), verbose: false, readOnly: true, output: output)
  await server.handleLineForTesting(
    #"{"jsonrpc":"2.0","id":1,"method":"messages.history","params":{"chat_id":1,"attachments":true}}"#
  )
  let history = try #require(output.responses.first?["result"] as? [String: Any])
  let messages = try #require(history["messages"] as? [[String: Any]])
  let attachments = try #require(messages.first?["attachments"] as? [[String: Any]])
  let index = try #require(
    attachments.firstIndex { $0["transfer_name"] as? String == "second.png" })
  await server.handleLineForTesting(
    #"{"jsonrpc":"2.0","id":2,"method":"attachments.read","params":{"message_id":1,"index":\#(index)}}"#
  )
  #expect(output.errors.isEmpty)
  let result = try #require(output.responses.last?["result"] as? [String: Any])
  #expect(result["mime_type"] as? String == "image/png")
  #expect(result["total_bytes"] as? Int == bytes.count)
  #expect(result["data_base64"] as? String == bytes.base64EncodedString())
}

@Test
func rpcAttachmentReadRejectsInvalidSelectors() async throws {
  let store = try CommandTestDatabase.makeStoreForRPC()
  let output = TestRPCOutput()
  let server = RPCServer(store: store, verbose: false, output: output)
  for params in [
    #"{"message_id":1}"#, #"{"message_id":0,"index":0}"#, #"{"message_id":1,"index":-1}"#,
    #"{"message_id":1,"index":true}"#, #"{"message_id":1,"index":0,"path":"file"}"#,
    #"{"message_id":999,"index":0}"#,
  ] {
    await server.handleLineForTesting(
      #"{"jsonrpc":"2.0","id":1,"method":"attachments.read","params":\#(params)}"#)
    let error = try #require(output.errors.last?["error"] as? [String: Any])
    #expect(rpcTestInt64Value(error["code"]) == -32602)
  }
  #expect(output.responses.isEmpty)
}

@Test(arguments: ["missing", "directory", "outside", "traversal", "symlink", "oversized"])
func rpcAttachmentReadRejectsUnavailableFiles(kind: String) async throws {
  let path = try CommandTestDatabase.makePathWithAttachment()
  let root = URL(fileURLWithPath: path).deletingLastPathComponent()
  defer { try? FileManager.default.removeItem(at: root) }
  let directory = root.appendingPathComponent("Attachments")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  let file = directory.appendingPathComponent("file")
  let outside = root.appendingPathComponent("private")
  try Data([42]).write(to: outside)
  var filename = file.path
  switch kind {
  case "directory":
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
  case "outside": filename = outside.path
  case "traversal": filename = directory.path + "/../private"
  case "symlink": try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
  case "oversized":
    try Data().write(to: file)
    let handle = try FileHandle(forWritingTo: file)
    try handle.truncate(atOffset: 16 * 1024 * 1024 + 1)
    try handle.close()
  default: break
  }
  try Connection(path).run("UPDATE attachment SET filename = ?", filename)
  let output = TestRPCOutput()
  let server = RPCServer(store: try MessageStore(path: path), verbose: false, output: output)
  await server.handleLineForTesting(
    #"{"jsonrpc":"2.0","id":1,"method":"attachments.read","params":{"message_id":1,"index":0}}"#)
  #expect(output.responses.isEmpty)
  let error = try #require(output.errors.first?["error"] as? [String: Any])
  #expect(rpcTestInt64Value(error["code"]) == -32603)
  #expect(
    error["data"] as? String
      == (kind == "oversized" ? "Attachment exceeds 16 MiB" : "Attachment unavailable"))
}
