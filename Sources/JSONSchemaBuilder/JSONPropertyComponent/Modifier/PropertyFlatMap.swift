import JSONSchema

extension JSONPropertyComponent {
  /// Flattens a double-optional output to a single optional.
  /// This is specifically useful for optional properties that use `.orNull()`,
  /// which creates a double-optional (T??) that needs to be flattened to T?.
  /// - Returns: A new component that flattens the double-optional output.
  public func flatMapOptional<Wrapped>()
    -> JSONPropertyComponents.FlatMapOptional<Self, Wrapped>
  where Output == Wrapped?? {
    .init(upstream: self, parser: .flattening)
  }
}

extension JSONProperty {
  /// Flattens a double-optional output to a single optional.
  /// This is specifically useful for optional properties that use `.orNull()`,
  /// which creates a double-optional (T??) that needs to be flattened to T?.
  /// - Returns: A new component that flattens the double-optional output.
  public func flatMapOptional<Wrapped>()
    -> JSONPropertyComponents.FlatMapOptional<Self, Wrapped>
  where Value.Output == Wrapped? {
    // The output of the value already is what the property should have.
    .init(upstream: self, parser: .optional)
  }
}

extension JSONPropertyComponents {
  public struct FlatMapOptional<Upstream: JSONPropertyComponent, Wrapped>: JSONPropertyComponent
  where Upstream.Output == Wrapped?? {
    enum Parser {
      case flattening
      /// Does the same as flattening the output of upstream, in less time.
      case direct((Upstream, [JSONKey: JSONValue]) -> Parsed<Wrapped?, ParseIssue>)
    }

    let upstream: Upstream
    let parser: Parser

    public var key: String { upstream.key }

    public var isRequired: Bool { upstream.isRequired }

    public var value: Upstream.Value { upstream.value }

    public func parse(_ input: [JSONKey: JSONValue]) -> Parsed<Wrapped?, ParseIssue> {
      switch parser {
      case .flattening: parseFlattening(input)
      case .direct(let parse): parse(upstream, input)
      }
    }

    // Inlining this would look up its types even if it isn't needed.
    @inline(never)
    private func parseFlattening(
      _ input: [JSONKey: JSONValue]
    ) -> Parsed<Wrapped?, ParseIssue> {
      switch upstream.parse(input) {
      case .valid(let output):
        // Flatten T?? to T?
        // If output is nil (property missing), return nil
        // If output is .some(nil) (property present but null), return nil
        // If output is .some(.some(value)), return value
        return .valid(output ?? nil)
      case .invalid(let error): return .invalid(error)
      }
    }
  }
}

extension JSONPropertyComponents.FlatMapOptional.Parser
where Upstream: DirectPropertyComponent, Upstream.Value.Output == Wrapped? {
  // Like ``CompactMap/Parser/required``, this knows the type of upstream as a whole.
  static var optional: Self { .direct { $0.parse($1, default: nil) } }
}
