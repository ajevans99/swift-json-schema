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
      case direct(
        (Upstream, inout PropertyInput, inout ComponentParser) throws(ComponentFailure) -> Wrapped?
      )
    }

    let upstream: Upstream
    let parser: Parser

    public var key: String { upstream.key }

    public var isRequired: Bool { upstream.isRequired }

    public var value: Upstream.Value { upstream.value }

    public func parse(_ input: [JSONKey: JSONValue]) -> Parsed<Wrapped?, ParseIssue> {
      ComponentParser.parse(input, with: self)
    }

    @_documentation(visibility: internal)
    public func output(
      from input: inout PropertyInput,
      with parser: inout ComponentParser
    ) throws(ComponentFailure) -> Wrapped? {
      switch self.parser {
      case .flattening: try flattenedOutput(from: &input, with: &parser)
      case .direct(let output): try output(upstream, &input, &parser)
      }
    }

    // Inlining this would look up its types even if it isn't needed.
    @inline(never)
    private func flattenedOutput(
      from input: inout PropertyInput,
      with parser: inout ComponentParser
    ) throws(ComponentFailure) -> Wrapped? {
      // Flatten T?? to T?
      // If output is nil (property missing), return nil
      // If output is .some(nil) (property present but null), return nil
      // If output is .some(.some(value)), return value
      try upstream.output(from: &input, with: &parser) ?? nil
    }
  }
}

extension JSONPropertyComponents.FlatMapOptional.Parser
where Upstream: DirectPropertyComponent, Upstream.Value.Output == Wrapped? {
  // Like ``CompactMap/Parser/required``, this knows the type of upstream as a whole. Passing `nil`
  // instead of a closure would look up the type of the optional.
  static var optional: Self {
    .direct { (upstream, input, parser) throws(ComponentFailure) in
      try upstream.output(from: &input, with: &parser, orWhenMissing: { nil })
    }
  }
}
