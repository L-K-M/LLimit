import Foundation

/// Parses OpenCode's workspace usage export. Its four input columns are
/// disjoint. A workspace may have many users, so consume one CSV record at a time.
enum OpenCodeCacheExport {
  typealias Counts = (cached: Double, total: Double)

  static func read(_ data: Data, today: String) -> (today: Counts, week: Counts)? {
    let formatter = ISO8601DateFormatter()
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.formatOptions = [.withFullDate]
    guard let midnight = formatter.date(from: today), formatter.string(from: midnight) == today else { return nil }
    let days = Set((0..<7).map { formatter.string(from: midnight.addingTimeInterval(Double($0) * -86_400)) })
    let boundaryDay = formatter.string(from: midnight.addingTimeInterval(-7 * 86_400))
    var daily: Counts = (0, 0), weekly: Counts = (0, 0)
    let tokenColumns = ["input_tokens", "cache_read_tokens", "cache_write_5m_tokens", "cache_write_1h_tokens"]
    var width = 0, dayColumn = 0
    var countColumns: [Int] = []
    let valid = forEachRow(in: data) { row in
      if width == 0 {
        guard Set(row).count == row.count, let day = row.firstIndex(of: "day") else { return false }
        countColumns = tokenColumns.compactMap { row.firstIndex(of: $0) }
        dayColumn = day
        width = row.count
        return countColumns.count == tokenColumns.count
      }
      guard row.count == width else { return false }
      let day = row[dayColumn]
      guard days.contains(day) || day == boundaryDay else { return false }
      let counts = countColumns.compactMap { index -> UInt64? in
        let field = row[index]
        guard !field.isEmpty, field.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return UInt64(field)
      }
      guard counts.count == tokenColumns.count else { return false }
      // The documented range is seven UTC dates. If an export also contains
      // the preceding partial boundary day, exclude it from both displayed windows.
      if day == boundaryDay { return true }
      let total = counts.reduce(0.0) { $0 + Double($1) }
      let reads = Double(counts[1])
      weekly.cached += reads
      weekly.total += total
      if row[dayColumn] == today {
        daily.cached += reads
        daily.total += total
      }
      return true
    }
    guard valid, width > 0 else { return nil }
    return (today: daily, week: weekly)
  }

  private static func forEachRow(in data: Data, accept: ([String]) -> Bool) -> Bool {
    // Parse bytes: Swift treats CRLF as a single Character, while CSV also
    // allows those two bytes to occur inside a quoted name.
    let bytes = Array(data)
    var position = 0
    while position < bytes.count {
      var row: [String] = []
      while true {
        let quoted = position < bytes.count && bytes[position] == 34
        var field: ArraySlice<UInt8>
        var unescaped: [UInt8] = []
        if quoted {
          position += 1
          var start = position
          while true {
            while position < bytes.count && bytes[position] != 34 { position += 1 }
            guard position < bytes.count else { return false }
            unescaped.append(contentsOf: bytes[start..<position])
            position += 1
            if position == bytes.count || bytes[position] != 34 { break }
            unescaped.append(34)
            position += 1
            start = position
          }
          field = unescaped[...]
        } else {
          let start = position
          while position < bytes.count && ![10, 13, 44].contains(bytes[position]) {
            guard bytes[position] != 34 else { return false }
            position += 1
          }
          field = bytes[start..<position]
        }
        guard let value = String(bytes: field, encoding: .utf8) else { return false }
        row.append(value)
        if position == bytes.count { return accept(row) }
        let delimiter = bytes[position]
        position += 1
        switch delimiter {
        case 44: continue
        case 13:
          guard position < bytes.count && bytes[position] == 10 else { return false }
          position += 1
        case 10: break
        default: return false
        }
        guard accept(row) else { return false }
        break
      }
    }
    return true
  }
}
