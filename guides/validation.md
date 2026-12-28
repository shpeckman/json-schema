---
title: Validating values and JSON Lines
description: Registries, errors, untrusted schemas, typed records and supported keywords
tags: [validation, jsonl]
---

# Validating values and JSON Lines

`JSON::Schema::Validator` checks `JSON::Any` values against JSON Schema draft 2020-12.

## Values

```crystal
validator = JSON::Schema::Validator.new(
  JSON.parse(%({"type": "object", "required": ["name"]}))
)

validator.valid?(JSON.parse(%({"name": "x"}))) # => true
validator.validate(JSON.parse("{}")).each { |error| puts error }
# => /: Missing required property "name"
```

A standalone validator resolves local `#` references only. Unknown references, invalid patterns and schemas that are neither objects nor booleans raise `JSON::Schema::InvalidSchemaError` when the validator is built.

### Untrusted schemas

Any malformed schema raises `InvalidSchemaError`, including one that applies itself to the same value endlessly, such as `{"$ref": "#"}`. Recursion into a part of the value, such as a tree of `children`, is fine.

`#validate` and `#valid?` raise `JSON::Schema::LimitError` when a pattern backtracks too much or schema and value are nested too deeply. Rescue both errors when schemas come from others.

Schemas written for JavaScript can hold patterns that PCRE2 does not compile. Pass `check_patterns: false` to ignore `pattern`:

```crystal
JSON::Schema::Validator.new(schema, check_patterns: false)
```

Each `JSON::Schema::Error` contains:

- `instance_location`: JSON Pointer of the failing value; an empty string means the root
- `schema_location`: absolute URI of the failing keyword
- `keyword` and `message`

When no `oneOf` or `anyOf` branch matches, errors from the closest branch follow the combinator's own error.

## Registries and references

Use `JSON::Schema::Registry` for schemas that reference each other. Each document is stored under its `$id`, or under the URI passed to `#add`. Relative references resolve against that URI. Nothing is fetched from the network.

```crystal
registry = JSON::Schema::Registry.new
registry.add(File.read("common.json")) # Uses its $id
registry.add(File.read("main.json"), "https://example.com/main.json")

validator = registry.validator(
  "https://example.com/main.json#/$defs/Item"
)
```

The fragment can be a JSON Pointer or an anchor. `#includes?(uri)` checks whether a document is registered. `JSON::Schema::Registry.new(other)` copies the documents of *other*, including its format and pattern settings, so a shared base can be extended without changing it.

`#add` replaces a document with the same URI and drops compiled nodes. Validators built earlier keep their old schemas.

To accept references to the 2020-12 metaschema, register a stand-in:

```crystal
registry.add(
  JSON::Any.new(true),
  "https://json-schema.org/draft/2020-12/schema"
)
```

## JSON Lines

A validator applies its schema to every line of a JSON Lines (JSONL or NDJSON) document. The source is an `IO` or a `String` containing the document, not a file path.

```crystal
validator = JSON::Schema::Validator.new(
  JSON.parse(%({"type": "object", "required": ["name"]}))
)
source = %({"name": "a"}\n{}\n{"name":\n)

validator.valid_jsonl?(source)                 # => false; stops at first failure
validator.validate_jsonl(source).map(&.number) # => [2, 3]

validator.each_jsonl(IO::Memory.new(source)) do |line|
  puts line.value if line.valid?
end
```

`#each_jsonl` reads one line at a time and yields valid and invalid lines. `#validate_jsonl` returns only failing lines.

Each `JSON::Schema::Line` has a 1-based `number`, parsed `value`, `errors` and `valid?`. Its string representation has one row per error, such as `line 2: /path: message`.

Malformed JSON produces a `nil` value and one error with keyword `parse` and an empty `schema_location`; later lines are still checked. Blank lines are skipped but counted.

## Typed JSON Lines

Pass a type to `Validator.new` to generate its schema automatically. Typed reads validate and then deserialize each record.

```crystal
struct Person
  include JSON::Serializable
  getter name : String
  getter age : Int32?

  def initialize(@name, @age = nil)
  end
end

validator = JSON::Schema::Validator.new(Person)
io = IO::Memory.new

JSON::Schema.write_jsonl(
  io,
  [Person.new("a", 1), Person.new("b")],
  validator
)

validator.each_jsonl(io.rewind, as: Person) do |line|
  if person = line.value
    puts person.name
  else
    STDERR.puts line
  end
end
```

The validator argument to `JSON::Schema.write_jsonl` is optional. With one, the first mismatch raises `JSON::Schema::InvalidLineError` before that line is written; its `#line` contains the failing record. Earlier lines remain written.

A schema-valid value that cannot deserialize, such as an integer too large for `Int32`, produces one error with keyword `deserialize`.

## Supported keywords

Supported keywords:

- References: `$ref`, `$defs`, `$id`, `$anchor`
- Any type: `type`, `enum`, `const`
- Objects: `properties`, `patternProperties`, `additionalProperties`, `unevaluatedProperties`, `required`, `dependentRequired`, `dependentSchemas`, `propertyNames`, `minProperties`, `maxProperties`
- Arrays: `prefixItems`, `items`, `additionalItems`, `contains`, `minContains`, `maxContains`, `minItems`, `maxItems`, `uniqueItems`, `unevaluatedItems`
- Numbers: `minimum`, `maximum`, `exclusiveMinimum`, `exclusiveMaximum`, `multipleOf`
- Strings: `minLength`, `maxLength`, `pattern`
- Composition: `allOf`, `anyOf`, `oneOf`, `not`, `if`, `then`, `else`
- Boolean schemas

Other keywords, including `$schema`, `default`, annotations and `$dynamicRef`, are ignored.

`pattern` uses PCRE2 with search semantics, unless disabled with `check_patterns: false`. String lengths count code points.

`format` is an annotation unless format assertion is enabled:

```crystal
JSON::Schema::Validator.new(schema, assert_formats: true)
JSON::Schema::Registry.new(assert_formats: true)
```

Checked formats are `date-time`, `date`, `time`, `email`, `uri`, `uri-reference`, `uuid`, `ipv4`, `ipv6`, `hostname` and `regex`.
