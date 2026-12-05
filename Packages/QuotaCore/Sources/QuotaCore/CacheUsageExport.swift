import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Reads an explicitly selected API response, Claude Code result, or Codex exec JSONL export.
public enum CacheUsageExport {
  private static let maximumBytes = 8 * 1_024 * 1_024

  public static func read(url: URL) throws -> CacheHitRate {
    let data = try readLocalFile(url)
    let decoder = JSONDecoder()
    do {
      if let record = try? decoder.decode(Record.self, from: data) {
        return try record.rate()
      }
      var threadID: String?
      var latestByThread: [String: Counts] = [:]
      var unidentified: Counts?
      var start = data.startIndex
      func consume(_ line: Data.SubSequence) throws {
        if line.allSatisfy({ [9, 13, 32].contains($0) }) { return }
        let record = try decoder.decode(Record.self, from: line)
        switch record.type {
        case "thread.started":
          guard unidentified == nil, let id = record.thread_id, !id.isEmpty,
                id == id.trimmingCharacters(in: .whitespacesAndNewlines) else { throw ExportError.unsupported }
          threadID = id
        case "turn.completed":
          // Codex serializes ThreadTokenUsage.total here, including earlier usage on resume.
          // Concatenated exports can start the same thread again.
          let counts = try record.codexCounts()
          if let id = threadID {
            if let previous = latestByThread[id] {
              guard counts.cached >= previous.cached, counts.input - counts.cached >= previous.input - previous.cached
              else { throw ExportError.unsupported }
            }
            latestByThread[id] = counts
          } else {
            guard unidentified == nil else { throw ExportError.unsupported }
            unidentified = counts
          }
        case "turn.started", "turn.failed", "item.started", "item.updated", "item.completed", "error":
          break
        default:
          throw ExportError.unsupported
        }
      }
      for index in data.indices where data[index] == 10 {
        try consume(data[start..<index])
        start = index + 1
      }
      try consume(data[start..<data.endIndex])
      var total = unidentified ?? Counts()
      for counts in latestByThread.values { try total.add(counts) }
      return try total.rate(label: codexLabel)
    } catch {
      throw ExportError.unsupported
    }
  }

  private static let codexLabel = "Codex thread lifetime at export"

  private static func readLocalFile(_ url: URL) throws -> Data {
    guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
          !url.path.utf8.contains(0) else { throw ExportError.file }
    let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw ExportError.file }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
          info.st_size >= 0, info.st_size <= maximumBytes else { throw ExportError.file }
    do {
      var data = Data()
      data.reserveCapacity(Int(info.st_size))
      while let chunk = try handle.read(upToCount: min(65_536, maximumBytes - data.count + 1)), !chunk.isEmpty {
        guard chunk.count <= maximumBytes - data.count else { throw ExportError.file }
        data.append(chunk)
      }
      return data
    } catch {
      throw ExportError.file
    }
  }

  private enum ExportError: LocalizedError {
    case file, unsupported
    var errorDescription: String? {
      switch self {
      case .file: "Choose a readable regular local file of 8 MiB or less."
      case .unsupported: "The export must contain a supported response with valid cache counters and a positive input-token total."
      }
    }
  }

  private struct Counts {
    var cached: UInt64 = 0
    var input: UInt64 = 0

    mutating func add(_ other: Counts) throws {
      cached = try Self.sum(cached, other.cached)
      input = try Self.sum(input, other.input)
    }

    static func sum(_ a: UInt64, _ b: UInt64) throws -> UInt64 {
      let result = a.addingReportingOverflow(b)
      guard !result.overflow else { throw ExportError.unsupported }
      return result.partialValue
    }

    static func inclusive(_ hits: UInt64?, total: UInt64?) throws -> Self {
      guard let hits, let total, hits <= total else { throw ExportError.unsupported }
      return Counts(cached: hits, input: total)
    }

    static func disjoint(_ hits: UInt64?, writes: UInt64?, uncached: UInt64?) throws -> Self {
      guard let hits, let writes, let uncached else { throw ExportError.unsupported }
      return try Counts(cached: hits, input: sum(sum(hits, writes), uncached))
    }

    func rate(label: String) throws -> CacheHitRate {
      guard let rate = CacheHitRate(label: label, cachedInput: Double(cached), totalInput: Double(input))
      else { throw ExportError.unsupported }
      return rate
    }
  }

  private struct Record: Decodable {
    let type: String?
    let thread_id: String?
    let object: String?
    let usage: Usage?
    let usageMetadata: GeminiUsage?
    let modelUsage: [String: ClaudeModelUsage]?

    func rate() throws -> CacheHitRate {
      switch type {
      case "turn.completed":
        return try codexCounts().rate(label: codexLabel)
      case "result":
        if let modelUsage, !modelUsage.isEmpty {
          // Each model's record is cumulative across this Claude Code run.
          // The top-level usage covers the main loop and overlaps these totals.
          var total = Counts()
          for model in modelUsage.values {
            try total.add(.disjoint(model.cacheReadInputTokens, writes: model.cacheCreationInputTokens,
                                    uncached: model.inputTokens))
          }
          return try total.rate(label: "Claude Code result in export")
        }
        return try anthropicCounts().rate(label: "Claude Code main loop in export")
      case "message":
        return try anthropicCounts().rate(label: "Anthropic-compatible response in export")
      case nil:
        if let usageMetadata {
          return try Counts.inclusive(usageMetadata.cachedContentTokenCount, total: usageMetadata.promptTokenCount)
            .rate(label: "Gemini response in export")
        }
        guard let usage else { throw ExportError.unsupported }
        if (object == nil || object == "response"), let details = usage.input_tokens_details {
          return try Counts.inclusive(details.cached_tokens, total: usage.input_tokens)
            .rate(label: "Responses API export")
        }
        if (object == nil || object == "chat.completion"), let details = usage.prompt_tokens_details {
          return try Counts.inclusive(details.cached_tokens, total: usage.prompt_tokens)
            .rate(label: "Chat Completions API export")
        }
        if object == nil, usage.cache_read_input_tokens != nil {
          return try anthropicCounts().rate(label: "Anthropic-compatible response in export")
        }
        throw ExportError.unsupported
      default:
        throw ExportError.unsupported
      }
    }

    func codexCounts() throws -> Counts {
      try .inclusive(usage?.cached_input_tokens, total: usage?.input_tokens)
    }

    private func anthropicCounts() throws -> Counts {
      try .disjoint(usage?.cache_read_input_tokens, writes: usage?.cache_creation_input_tokens, uncached: usage?.input_tokens)
    }
  }

  private struct Usage: Decodable {
    let input_tokens, prompt_tokens, cached_input_tokens, cache_read_input_tokens, cache_creation_input_tokens: UInt64?
    let input_tokens_details, prompt_tokens_details: Details?
    struct Details: Decodable { let cached_tokens: UInt64? }
  }
  private struct GeminiUsage: Decodable { let cachedContentTokenCount, promptTokenCount: UInt64? }
  private struct ClaudeModelUsage: Decodable { let cacheReadInputTokens, cacheCreationInputTokens, inputTokens: UInt64? }
}
