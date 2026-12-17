# Code style and declaration order

Apply the same conventions throughout each language, including tests and the
example. Follow the language's conventions rather than imposing one declaration
order on Dart, Kotlin and Swift. Generated sources are excluded.

Test filenames and grouping follow the [test guidelines](test-guidelines.md).
Describe data by its meaning. Leave out where it came from or which method
supplies it. See the [comment guidelines](comment-guidelines.md).

## Responsibilities and state

- Give each class one responsibility that can be described in a short sentence.
  Split a class when an operation has its own state, lifetime or failure handling.
  Keep closely related operations together. Remove layers that only forward calls
  or duplicate another object's decisions.
- Declare operations as methods of the type that owns the behavior. Do not
  declare standalone functions at file scope in production, examples or tests.
  Use an instance method for work involving object state and a static method
  for operations shared by the type. In Kotlin, put shared methods and
  extension functions inside the responsible object or companion object.
  Keep test helpers with their fixture and register Dart test groups directly
  in `main`. Required entry points such as Dart's `main` stay at file scope.
- Keep mutable state private to its owner. Expose read-only observations and
  methods that perform complete operations. A caller should never have to set
  several flags in the right order to make another object consistent. Kotlin
  `private set` and Swift `private(set)` are suitable for observable values.
  Keep callback and delegate registration compatible with the platform contract.
- Expose immutable input values directly. A read-only reference to a mutable
  collection, notifier or camera still allows mutation. Keep owned resources
  private and expose only the operations or read-only views consumers need.
- Derive state from existing values when possible. Use an enum or a single
  pending operation for mutually exclusive phases. Keep independent conditions
  separate. Retain identity checks, locks or cancellation tokens when they
  protect a specific lifetime or ordering guarantee.
- Put shared behavior in Dart when both platforms need the same decision.
  Keep device capabilities, platform argument decoding, thread affinity and
  resource cleanup with the native component that enforces them.

## Scanner lifecycle and configuration

- A widget supplies a complete desired configuration and reports Flutter
  visibility changes. The controller owns the accepted settings, validation,
  configuration comparison and derived presentation state. A widget reads
  the controller's decisions about preview, crop, recognition and focus.
- Keep the Flutter key stable across ordinary rebuilds. Change it for an
  explicit restart. Avoid a second widget session identifier.
  `BarcodeScannerController` allocates its own `id`. Capture and subscription
  identifiers belong to their respective owners so late events cannot reach
  a replacement.
- Define local validation in `ScannerSettings`. Preserve the last accepted
  value for each rejected field and continue applying independent changes.
  Pair `onSettingsStart` with one `onSettingsResult` for each batch.
  Keep critical session failures in `onError`. Restoring a control to its
  accepted value must not issue another command.
- The capture session compares desired and applied settings. Apply only
  differences, including explicit resets. When a command finishes, check the
  latest request before issuing more work. Avoid restarting for ordinary
  settings changes or retrying failed commands on unrelated rebuilds.
- Keep fallible registration separate from local construction when an object
  must remain usable after failure. The operation owner handles synchronous
  and asynchronous failures once, preserves the stack and ignores stale
  callbacks. The widget delivers errors to its current handler without
  capturing a controller to check its identity.
- Make completion guarantees explicit. Await cleanup that belongs to a
  shutdown operation. Keep independent work concurrent and handle failures
  without skipping other cleanup. Use a named helper when nesting futures
  obscures which work the caller waits for.

When simplifying, compare observable behavior and cost. Check camera restarts,
native calls, frame copies and work on the frame path. Exercise the affected
failure, retry, pause and handoff cases using the [test guidelines](test-guidelines.md).

## Enum mapping fallbacks

On every platform, when an enum has an `unknown` value, use it when no mapping
matches. Decoding an unrecognized code must return that enum value rather than
throwing, asserting non-null or selecting an unrelated value. Encoding an
unmapped enum value must return the code assigned to `unknown`.

Keep the unknown code in one place, shared by the mapping and its fallback.
Do not implement the fallback by recursively calling the same mapping accessor.
In Dart, use an exhaustive `switch (this)` in the `code` getter. Give each enum
value its own branch so the analyzer flags new values that lack a code.
Build the reverse lookup from `MyEnum.values` and decode with
`valuesByCode[code] ?? MyEnum.unknown`.

For enums without `unknown`, preserve their explicit decoding contract; do not
invent a fallback or silently substitute the first value. This rule concerns a
missing enum mapping, not unrelated validation errors.

## Dart

Use [Effective Dart](https://dart.dev/effective-dart) for style, documentation,
usage and API design. `flutter_lints` includes the recommended Dart rules and
Flutter-specific rules. Version 5 supports this package's minimum Dart 3.7 SDK;
do not raise the minimum SDK just to adopt a newer lint package.

Use this consistent class layout:

1. Constructors, with the unnamed constructor before named constructors.
2. Static fields and constants.
3. Instance fields.
4. Getters and setters, keeping each property's accessors together.
5. Methods, grouped by operation, with the main operation before its helpers.

Enum values precede these members. Keep lifecycle overrides in lifecycle order.
Preserve the relative order of field initializers. Do not sort fields by
mutability at the expense of related state or initialization dependencies.
Constructors-first is enforced by an optional SDK lint; the complete layout
above is our project convention, not a claim that Effective Dart mandates it.

In particular:

- Use `package:mlkit_scanner/...` for imports and exports of library files.
  Keep imports of test helpers outside `lib/` relative to the test file.
- Use `UpperCamelCase` for types and `lowerCamelCase` for members, variables,
  parameters and constants. Use `lowercase_with_underscores` for source files.
- Prefer clear, consistent names and explicit types at API boundaries. Let local
  variable types be inferred when their meaning is clear.
- Prefer `final` for state that is assigned once and `const` when appropriate.
  Initialize non-nullable fields in declarations or constructor initializer
  lists; use `late` only when initialization must actually be deferred.
- For widgets and immutable values such as `Barcode` and `CropRect`, use
  public `final` fields and initializing formals such as `required this.onScan`
  and `this.left = 0`. Use a separate typed parameter when construction
  transforms the input or protects mutable state. Avoid private backing
  fields and forwarding getters for unchanged values.
- Use getters for property-like, side-effect-free access; use methods for work.
  Avoid redundant accessor methods for ordinary fields.
- Keep asynchronous return types and error propagation explicit. Await required
  work; mark intentional fire-and-forget work with `unawaited` and handle failures.
- Preserve existing public names and contracts during style-only cleanup.
  Renaming an exported API, including legacy acronym spellings, needs a separate
  compatibility decision.

Run `dart format` with the repository's configured width of 140. Do not hand-wrap
code differently to satisfy an editor's local settings.

The [comment guidelines](comment-guidelines.md) take precedence for placement:
document construction above the type and inherited contracts at their original
declarations, without comments above constructors or overrides.

## Kotlin

Follow the official [Kotlin coding conventions](https://kotlinlang.org/docs/coding-conventions.html#class-layout).
The primary constructor stays in the class header. Inside classes and objects:

1. Property declarations and `init` blocks, in their required execution order.
2. Secondary constructors.
3. Methods.
4. The companion object.

Apply the same layout within companion objects. Keep custom accessors attached
to their properties. Group related methods and keep overloads adjacent; use
high-level operations before their helpers where that preserves logical groups.
Keep interface implementations in interface declaration order, with private
helpers next to the operations they support. Put nested types near their use;
externally used nested types belong at the end.

Moving a property past an `init` block can change behavior. Preserve their
relative order; do not replace construction with lazy or deferred initialization
just to satisfy a visual grouping preference.

## Swift

Use the [Swift API Design Guidelines](https://www.swift.org/documentation/api-design-guidelines/)
for API naming and clarity. For declaration order, adopt the standard
[SwiftLint `type_contents_order`](https://realm.github.io/SwiftLint/type_contents_order.html)
configuration as the project convention:

1. Enum cases.
2. Type aliases and associated types.
3. Nested types.
4. Type properties (`static` / `class`).
5. Instance properties, including computed properties and their accessors.
6. Inspectable properties and outlets.
7. Initializers.
8. Type methods.
9. View lifecycle methods.
10. Interface Builder actions.
11. Other methods, grouped by operation, with the main operation before helpers.
12. Subscripts.
13. Deinitializers.

This is an explicit SwiftLint convention, not an ordering requirement imposed
by the Swift language. Preserve property initializer order within each group.

## Checks

Run these commands from the repository root:

```sh
dart format --output=none --set-exit-if-changed lib test example/lib
flutter analyze
flutter test
./example/android/gradlew -p tools/lint/android detekt
swiftlint lint --strict --config .swiftlint.yml
```

On Windows use `gradlew.bat`. Detekt runs in a separate Gradle project so lint
dependencies are not added to applications that consume the plugin. It checks
production Kotlin, tests and the example with `ClassOrdering`. SwiftLint checks
the iOS sources, tests and example; run it on a host with SwiftLint installed.

The tools enforce constructor placement in Dart and member categories in Kotlin
and Swift. Logical grouping, initialization dependencies and method call order
still need review. Do not add a custom call-graph linter: recursive calls cannot
have a strict textual order, and shared helpers may serve several operations.

When declarations move, preserve method bodies, attached comments and
annotations, resource lifetime and initialization order. Run the existing
platform tests after changes; declaration ordering must not change behavior.
