import Foundation
import Testing

@testable import IMsgCore
@testable import IMsgRPC

@Test
func rpcReadOnlyReportsLocalReadsWithoutProbingTheBridge() async throws {
  let output = TestRPCOutput()
  let server = RPCServer(
    store: try CommandTestDatabase.makeStoreForRPC(), verbose: false, readOnly: true,
    output: output,
    isBridgeReady: {
      Issue.record("Read-only status must not probe the bridge")
      return false
    })
  for method in ["initialize", "status"] {
    await server.handleLineForTesting(
      #"{"jsonrpc":"2.0","id":1,"method":"\#(method)"}"#)
    let result = try #require(output.responses.last?["result"] as? [String: Any])
    for key in ["methods", "supported_methods"] {
      let methods = try #require(result[key] as? [String])
      #expect(methods.contains("messages.history"))
      #expect(methods.contains("attachments.read"))
      #expect(methods.contains("watch.subscribe"))
      for descriptor in rpcMethodDescriptors
      where descriptor.lane == .mutation || descriptor.bridge != .none {
        #expect(Set(methods).isDisjoint(with: descriptor.names))
      }
    }
  }
  #expect(output.responses.count == 2)
  #expect(output.errors.isEmpty)
}

@Test
func rpcReadOnlyRejectsWritesAndAliasesBeforeDispatch() async throws {
  let output = TestRPCOutput()
  let server = RPCServer(
    store: try CommandTestDatabase.makeStoreForRPC(), verbose: false, readOnly: true,
    output: output,
    sendMessage: { options in
      Issue.record("Read-only RPC must not send")
      return options
    },
    isBridgeReady: { false })
  let send = #"{"to":"+123","text":"test"}"#
  await server.handleLineForTesting(
    #"{"jsonrpc":"2.0","method":"send","params":\#(send)}"#)
  #expect(output.outputs.isEmpty)
  let blocked = [
    "send", "read", "chats.delete", "messages.poll.vote", "handles.check", "icloud.sync",
  ]
  for method in blocked {
    await server.handleLineForTesting(
      #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":\#(send)}"#)
  }
  #expect(output.errors.count == blocked.count)
  for response in output.errors {
    let error = try #require(response["error"] as? [String: Any])
    #expect(rpcTestInt64Value(error["code"]) == -32601)
  }
  await server.handleLineForTesting(
    #"{"jsonrpc":"2.0","id":2,"method":"chats.list"}"#)
  #expect(output.responses.count == 1)
}

@Test
func rpcReadOnlyRejectsAttachmentConversion() async throws {
  let output = TestRPCOutput()
  let server = RPCServer(
    store: try CommandTestDatabase.makeStoreForRPC(), verbose: false, readOnly: true, output: output
  )
  for (method, params) in [
    ("messages.history", #"{"chat_id":1,"convert_attachments":true}"#),
    ("messages.after", #"{"since_rowid":0,"convert_attachments":true}"#),
    ("watch.subscribe", #"{"convert_attachments":true}"#),
  ] {
    await server.handleLineForTesting(
      #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":\#(params)}"#)
  }
  #expect(output.errors.count == 3)
  for response in output.errors {
    let error = try #require(response["error"] as? [String: Any])
    #expect(rpcTestInt64Value(error["code"]) == -32602)
    #expect(error["data"] as? String == "convert_attachments is unavailable in read-only mode")
  }
}
