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
      case direct((Upstream, [JSONKey: JSONValue]) -> Parsed<NewOutput, ParseIssue>)
    }

    let upstream: Upstream
    let parser: Parser

    public var key: String { upstream.key }

    public let isRequired = true

    public var value: Upstream.Value { upstream.value }

    public func parse(_ input: [JSONKey: JSONValue]) -> Parsed<NewOutput, ParseIssue> {
      switch parser {
      case .transforming(let transform): parse(input, transform: transform)
      case .direct(let parse): parse(upstream, input)
      }
    }

    // Inlining this would look up its types even if it isn't needed.
    @inline(never)
    private func parse(
      _ input: [JSONKey: JSONValue],
      transform: @Sendable (Upstream.Output) -> NewOutput?
    ) -> Parsed<NewOutput, ParseIssue> {
      switch upstream.parse(input) {
      case .valid(let output):
        guard let newOutput = transform(output) else {
          // TODO: This isn't as generic as `compactMap` concept and leaks usage.
          // Would be better to use a closure for ParseIssue or change transform closure?
          return .error(.missingRequiredProperty(property: key))
        }
        return .valid(newOutput)
      case .invalid(let error): return .invalid(error)
      }
    }
  }
}

extension JSONPropertyComponents.CompactMap.Parser
where Upstream: DirectPropertyComponent, NewOutput == Upstream.Value.Output {
  // Here, the closure knows the type of upstream as a whole. A closure in a method of upstream
  // would only know what that is made of, and look the type up for every value.
  static var required: Self { .direct { $0.parseRequired($1) } }
}
