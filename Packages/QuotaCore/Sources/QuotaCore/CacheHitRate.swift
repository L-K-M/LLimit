import Foundation

/// Share of input tokens served from cache for the named source and time window.
public struct CacheHitRate: Codable, Hashable, Sendable {
  public let label: String
  public let fraction: Double

  public init?(label: String, fraction: Double) {
    guard !label.isEmpty, label.count <= 100, label.rangeOfCharacter(from: .controlCharacters) == nil,
          fraction.isFinite, (0...1).contains(fraction) else { return nil }
    self.label = label
    self.fraction = fraction
  }

  public init?(label: String, cachedInput: Double, totalInput: Double) {
    guard cachedInput.isFinite, totalInput.isFinite, totalInput > 0, cachedInput >= 0, cachedInput <= totalInput else { return nil }
    self.init(label: label, fraction: cachedInput / totalInput)
  }

  public var displayPercent: String {
    String(format: "%.1f%%", locale: Locale(identifier: "en_US_POSIX"), fraction * 100)
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let label = try values.decode(String.self, forKey: .label)
    let fraction = try values.decode(Double.self, forKey: .fraction)
    guard let valid = Self(label: label, fraction: fraction) else {
      throw DecodingError.dataCorruptedError(forKey: .fraction, in: values, debugDescription: "Invalid cache hit rate")
    }
    self = valid
  }
}
