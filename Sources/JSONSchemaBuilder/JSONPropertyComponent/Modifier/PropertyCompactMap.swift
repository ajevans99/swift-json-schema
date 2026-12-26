import JSONSchema

extension JSONPropertyComponent {
  /// Transforms the validated output of the property component's value by applying a transform. If the transform returns `nil`, the output sends a validation error.
  /// This effectively transforms the validation output to be non-optional and therefore marks the property as required.
  /// - Parameter transform: The transform to apply to the output.
  /// - Returns: A new component that applies the transform.
  public func compactMap<NewOutput>(
    _ transform: @Sendable @escaping (Output) -> NewOutput?
  ) -> JSONPropertyComponents.CompactMap<Self, NewOutput> {
    .init(upstream: self, parser: .transforming(transform))
  }
}

extension JSONPropertyComponents {
  public struct CompactMap<Upstream: JSONPropertyComponent, NewOutput>: JSONPropertyComponent {
    enum Parser {
      case transforming(@Sendable (Upstream.Output) -> NewOutput?)
      /// Does the same as transforming the output of upstream, in less time.
      case direct(
        (Upstream, inout PropertyInput, inout ComponentParser) throws(ComponentFailure) -> NewOutput
      )
    }

    let upstream: Upstream
    let parser: Parser

    public var key: String { upstream.key }

    public let isRequired = true

    public var value: Upstream.Value { upstream.value }

    public func parse(_ input: [JSONKey: JSONValue]) -> Parsed<NewOutput, ParseIssue> {
      ComponentParser.parse(input, with: self)
    }

    @_documentation(visibility: internal)
    public func output(
      from input: inout PropertyInput,
      with parser: inout ComponentParser
    ) throws(ComponentFailure) -> NewOutput {
      switch self.parser {
      case .transforming(let transform):
        try output(from: &input, with: &parser, transform: transform)
      case .direct(let output):
        try output(upstream, &input, &parser)
      }
    }

    // Inlining this would look up its types even if it isn't needed.
    @inline(never)
    private func output(
      from input: inout PropertyInput,
      with parser: inout ComponentParser,
      transform: @Sendable (Upstream.Output) -> NewOutput?
    ) throws(ComponentFailure) -> NewOutput {
      let output = try upstream.output(from: &input, with: &parser)
      guard let newOutput = parser.call(transform, with: output) else {
        // TODO: This isn't as generic as `compactMap` concept and leaks usage.
        // Would be better to use a closure for ParseIssue or change transform closure?
        throw parser.failure(.missingRequiredProperty(property: key))
      }
      return newOutput
    }
  }
}

extension JSONPropertyComponents.CompactMap.Parser
where Upstream: DirectPropertyComponent, NewOutput == Upstream.Value.Output {
  // Here, the closure knows the type of upstream as a whole. A closure in a method of upstream
  // would only know what that is made of, and look the type up for every value.
  static var required: Self {
    .direct { (upstream, input, parser) throws(ComponentFailure) in
      try upstream.requiredOutput(from: &input, with: &parser)
    }
  }
}
