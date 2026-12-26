import Foundation

extension URL {
  /// The URL up to the fragment.
  var withoutFragment: URL? {
    if let url = plainURLWithoutFragment { return url }
    var components = URLComponents(url: self, resolvingAgainstBaseURL: true)
    components?.fragment = nil
    return components?.url
  }

  /// The same for URLs that are so simple that taking them apart and putting them together again
  /// can't change anything else about them. That is many times slower than looking at them.
  private var plainURLWithoutFragment: URL? {
    guard baseURL == nil else { return nil }
    let string = absoluteString
    guard let scheme = ["https://", "http://"].first(where: string.hasPrefix) else { return nil }

    var isPath = false
    var length = 0
    for character in string.utf8.dropFirst(scheme.utf8.count) {
      switch character {
      case UInt8(ascii: "a") ... UInt8(ascii: "z"), UInt8(ascii: "0") ... UInt8(ascii: "9"),
        UInt8(ascii: "."), UInt8(ascii: "-"):
        break
      case UInt8(ascii: "A") ... UInt8(ascii: "Z"), UInt8(ascii: "_"), UInt8(ascii: "~"),
        UInt8(ascii: "$"):
        guard isPath else { return nil }
      case UInt8(ascii: "/"):
        guard length > 0 else { return nil }
        isPath = true
      case UInt8(ascii: "#"):
        guard isPath else { return nil }
        return URL(string: String(string.prefix(scheme.utf8.count + length)))
      default:
        return nil
      }
      length += 1
    }
    return length > 0 ? self : nil
  }
}
