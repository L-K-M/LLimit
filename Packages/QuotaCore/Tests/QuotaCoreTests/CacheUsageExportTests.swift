import Foundation
import XCTest
@testable import QuotaCore

final class CacheUsageExportTests: XCTestCase {
  private func rate(_ json: String) throws -> CacheHitRate {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try Data(json.utf8).write(to: url)
    return try CacheUsageExport.read(url: url)
  }

  func testInputTotalsIncludeCachedTokensForResponsesChatAndGemini() throws {
    let responses = try rate("""
    {
      "object":"response","usage":{"input_tokens":100,"output_tokens":400,
      "input_tokens_details":{"cached_tokens":80},"total_tokens":500}
    }
    """)
    XCTAssertEqual(responses.fraction, 0.8)
    XCTAssertEqual(try rate(#"{"object":"chat.completion","usage":{"prompt_tokens":100,"prompt_tokens_details":{"cached_tokens":0},"total_tokens":200}}"#).fraction, 0)
    XCTAssertEqual(try rate(#"{"usageMetadata":{"cachedContentTokenCount":90,"promptTokenCount":100,"totalTokenCount":300}}"#).fraction, 0.9)
  }

  func testAnthropicMessagesIncludeBothNewInputAndCacheWrites() throws {
    let value = try rate(#"{"type":"message","usage":{"cache_read_input_tokens":50,"cache_creation_input_tokens":10,"input_tokens":40,"output_tokens":350}}"#)
    XCTAssertEqual(value.fraction, 0.5)
    XCTAssertThrowsError(try rate(#"{"type":"message","usage":{"cache_read_input_tokens":50,"input_tokens":40}}"#))
  }

  func testCodexCountsOnlyCompletedTurnsAndWeightsByInput() throws {
    let transcript = """
    {"type":"thread.started","thread_id":"thread"}
    {"type":"turn.started"}
    {"type":"item.completed","item":{"usage":{"cached_input_tokens":600,"input_tokens":601}}}
    {"type":"turn.completed","usage":{"input_tokens":100,"cached_input_tokens":90}}

    {"type":"turn.started"}
    {"type":"turn.completed","usage":{"input_tokens":900,"cached_input_tokens":0}}
    """
    XCTAssertEqual(try rate(transcript).fraction, 0.09)
    XCTAssertThrowsError(try rate(transcript + "\n" + #"{"type":"turn.completed","usage":{"input_tokens":10}}"#))
    XCTAssertThrowsError(try rate(#"{"type":"token_count","usage":{"input_tokens":100,"cached_input_tokens":90}}"#))
  }

  func testClaudeCodeFinalTotalsIncludeSubagentsAndAvoidRepeatedCumulativeCounters() throws {
    let result = """
    {"type":"result","usage":{"input_tokens":20,"cache_read_input_tokens":0,"cache_creation_input_tokens":0},
     "modelUsage":{
       "model-a":{"inputTokens":30,"cacheCreationInputTokens":10,"cacheReadInputTokens":50},
       "model-b":{"inputTokens":10,"cacheCreationInputTokens":0,"cacheReadInputTokens":0}
     }}
    """
    XCTAssertEqual(try rate(result).fraction, 0.5)
    let legacy = #"{"type":"result","usage":{"cache_read_input_tokens":80,"cache_creation_input_tokens":10,"input_tokens":10}}"#
    XCTAssertEqual(try rate(legacy).fraction, 0.8)
    XCTAssertTrue(try rate(legacy).label.contains("main loop"))
    // A result can contain tokens from every previous turn. Never sum a Claude result stream.
    XCTAssertThrowsError(try rate(legacy + "\n" + legacy))
  }

  func testInvalidAndAbsentTokenCountsFailWithoutEchoingPrivateContent() throws {
    let invalid = [
      #"{"usageMetadata":{"promptTokenCount":12}}"#,
      #"{"usageMetadata":{"promptTokenCount":0,"cachedContentTokenCount":0}}"#,
      #"{"usageMetadata":{"promptTokenCount":10,"cachedContentTokenCount":11}}"#,
      #"{"usageMetadata":{"promptTokenCount":10,"cachedContentTokenCount":-1}}"#,
      #"{"usageMetadata":{"promptTokenCount":10,"cachedContentTokenCount":true}}"#,
      #"{"usageMetadata":{"promptTokenCount":10,"cachedContentTokenCount":2.5}}"#,
      #"{"type":"message","usage":{"cache_read_input_tokens":18446744073709551615,"cache_creation_input_tokens":1,"input_tokens":1}}"#,
      #"{"object":"chat.completion.chunk","usage":{"prompt_tokens":9,"prompt_tokens_details":{"cached_tokens":7}}}"#,
      #"{"secret":"private-test-material","usage":bad}"#
    ]
    for fixture in invalid {
      XCTAssertThrowsError(try rate(fixture)) { error in
        XCTAssertFalse(error.localizedDescription.contains("private-test-material"))
      }
    }
  }

  func testOnlyBoundedRegularLocalFilesAreRead() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("fixture"), link = root.appendingPathComponent("link")
    try Data(#"{"usageMetadata":{"promptTokenCount":5,"cachedContentTokenCount":2}}"#.utf8).write(to: file)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    XCTAssertThrowsError(try CacheUsageExport.read(url: link))
    XCTAssertThrowsError(try CacheUsageExport.read(url: root))
    XCTAssertThrowsError(try CacheUsageExport.read(url: XCTUnwrap(URL(string: "https://example.invalid/fixture"))))
    let handle = try FileHandle(forWritingTo: file)
    try handle.truncate(atOffset: 8 * 1_024 * 1_024 + 1)
    try handle.close()
    XCTAssertThrowsError(try CacheUsageExport.read(url: file))
  }
}
