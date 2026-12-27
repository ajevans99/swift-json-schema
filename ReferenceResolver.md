# ReferenceResolver

`ReferenceResolver` resolves `$ref` and `$dynamicRef` against a base URI using the
context's registered documents, identifiers, anchors, and compiled-schema caches.
It does not perform HTTP requests or asynchronous loading. Applications load external
documents and supply their parsed values through `Context(remoteSchema:)`.

## Connected References

Evaluations follow references all the time, so `ReferenceLinker` connects the ones that can't lead
anywhere else with their targets while a document is compiled. Evaluations never ask the resolver
about them. This applies to:

- `$ref` with only a pointer, such as `#/$defs/name`, that leads into the resource around it. In
  Draft 7, nothing beside a `$ref` is compiled, so references to there aren't connected.
- `$dynamicRef` with the name of a `$dynamicAnchor` in the root resource, as in the schemas of
  recursive `@Schemable` types. The outermost anchor wins, so nothing overrides it in evaluations
  that start in that resource. All others that get to the reference still ask the resolver.

Connecting a reference compiles the definition that it leads to. Documents with more than 32
definitions aren't connected, because instances rarely need all of them. They compile a definition
when the first evaluation gets to it.

If every reference of a document is connected, the linker also finds out whether they can lead in
circles. If they can't, evaluations are certain to have an outcome and may stop at a failure.

## Resolution Flow

If the reference is only a pointer and the resource around it has been compiled, the pointer leads
to a part of the compiled schema, and none of these steps are needed. Otherwise:

1. **Convert the reference** – The reference string is resolved relative to the base URI to form an absolute `URL`. If the reference cannot be parsed, a `ReferenceResolverError.invalidReferenceURI` is thrown.
2. **Load the base schema** – `fetchSchema(for:)` retrieves the schema referenced by the URL. The lookup order is:
   - If the URL is that of a bundled meta‑schema, that is loaded with its own dialect and context. This allows schemas to refer to their own meta‑schema (for example when validating other schemas). The Draft 7 meta‑schema refers to itself, so inside of it this doesn't apply.
   - A cached schema for the URL, if one exists.
   - A schema registered via `$id` in the identifier registry.
   - A schema stored in the remote schema storage.
   - A workaround for URN references that rely on the base URI.
3. **Resolve fragments or anchors** – If the reference contains a fragment or anchor, `resolveFragmentOrAnchor` locates the subschema within the loaded base schema. It is only compiled again if that could make a difference, for example because its base URI is another one.
4. **Return the resolved schema** – If none of the steps succeed, `ReferenceResolverError.unresolvedReference` is thrown.

## Caching, dynamic scope, and ownership

The resolver caches its initial static target. Compiled remote documents are cached
under their retrieval URI and canonical `$id`; relative references still use the
document's declared base URI.

Where a `$dynamicRef` leads depends on the dynamic scope if its initial target defines
the matching `$dynamicAnchor`. Evaluations remember each decision together with what it
was based on. One that only depends on the outermost resource, or on which anchors exist,
is the same in every evaluation that starts there, so later evaluations of the schema use
it too. All others are only valid until the evaluation leaves the resources that they
depend on. Dynamic overrides are never cached as static targets.

Threads that share a schema would compete for the reference counts of its parts, so
nothing on the way of an evaluation is retained. These ownership boundaries make that safe:

- Public schemas retain the context's storage. The storage owns every compiled document
  and target, and compiled schemas only borrow it.
- Resolvers and connected references refer to local targets without retaining them. The
  storage never replaces a target. If several threads resolve a reference at once, the
  first target wins and all of them use it.
- Results retain the schema that the evaluation started with, not the one that they are about.
- Meta-schema targets have independent contexts and are retained by the resolver.

Preserve them when changing caching. Otherwise recursive references can create retain
cycles, or evaluations can end up with schemas that are gone.

## Evaluations that change the context

Resolving a reference can load a document, or compile a part of one that no keyword refers to.
Either can declare identifiers and anchors, and other references may lead elsewhere from then on.
A result still has to describe the evaluation that it is from, although its errors and annotations
are only worked out once someone reads them. So these rules apply:

- An evaluation that only finds out about the outcome never changes the context. If it gets to a
  reference that can't be resolved without that, it gives up. The instance is then evaluated again,
  and that evaluation resolves references and records everything right away.
- The context counts the versions of its `$dynamicAnchor`s. An evaluation only sees the ones that
  there were when it started, until it resolves a reference itself. Schemas that it is already in
  don't gain anchors, only the ones that it enters after that. Describing an outcome starts with
  the same version again and sticks to it. The evaluation before has followed every reference that
  could add anchors, so if there are new ones, they are from somewhere else.
- Typed parsing only uses a compiled definition again as long as no evaluation has declared
  anything in its context, so a value never affects how another one is parsed.
- An evaluation that stops at a failure doesn't follow the references after it. It only does that
  if those can't have any effect: either all references of the document are connected, or
  `ReferenceSurvey` has found out that each of them leads to a place in the same resource that is
  already known, and that the context knows all of its anchors. It looks into that once an instance
  is invalid. In all other documents, such as ones that refer to others or have another `$id`
  inside, evaluations go on after a failure as far as there are references, so an invalid instance
  takes about as long as a valid one.

## Measuring changes

The [benchmark suite](Benchmarks/README.md) already includes reference-heavy construction,
validation, and output workloads. Compare time and allocations before changing caches;
there is no network-fetch cost in these paths. It only uses one thread, so also measure
several with the same schema.
