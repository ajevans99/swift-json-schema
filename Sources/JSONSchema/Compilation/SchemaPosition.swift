/// A pointer to a schema that shares its beginning with the schemas around it.
///
/// Compiling a schema visits everything inside it, but few of the pointers are ever needed, so
/// they are only put together on demand.
enum SchemaPosition: Sendable {
  case root(JSONPointer)
  /// The value of a keyword, or a member or element of its value.
  case inside(KeywordContext, keyword: String, member: JSONPointer.Component? = nil)

  /// Whether it is the root of a document.
  var isRoot: Bool {
    if case .root(let pointer) = self { pointer.isRoot } else { false }
  }

  var pointer: JSONPointer {
    if case .root(let pointer) = self { return pointer }
    var path: [JSONPointer.Component] = []
    appendComponents(to: &path, before: 0)
    return JSONPointer(path: path)
  }

  /// Appends the components of the pointer to an empty path that more will follow in.
  private func appendComponents(to path: inout [JSONPointer.Component], before count: Int) {
    switch self {
    case .root(let pointer):
      path.reserveCapacity(pointer.path.count + count)
      path.append(contentsOf: pointer.path)
    case .inside(let context, let keyword, let member):
      context.position.appendComponents(to: &path, before: count + (member == nil ? 1 : 2))
      path.append(.key(keyword))
      if let member { path.append(member) }
    }
  }

  func isSame(as other: SchemaPosition) -> Bool {
    InnermostFirst(self).elementsEqual(InnermostFirst(other))
  }

  /// The components of a pointer, starting with the last one.
  private struct InnermostFirst: Sequence, IteratorProtocol {
    private var position: SchemaPosition
    private var didReturnMember = false
    private var rootCount: Int?

    init(_ position: SchemaPosition) {
      self.position = position
    }

    mutating func next() -> JSONPointer.Component? {
      switch position {
      case .inside(let context, let keyword, let member):
        if let member, !didReturnMember {
          didReturnMember = true
          return member
        }
        didReturnMember = false
        position = context.position
        return .key(keyword)
      case .root(let pointer):
        let count = rootCount ?? pointer.path.count
        guard count > 0 else { return nil }
        rootCount = count - 1
        return pointer.path[count - 1]
      }
    }
  }
}
