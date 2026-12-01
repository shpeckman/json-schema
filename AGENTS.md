# json-schema

Crystal shard: generates JSON Schemas from Crystal types and validates `JSON::Any` values against JSON Schemas (draft 2020-12).

## Install

```yaml
dependencies:
  json-schema:
    github: spider-gazelle/json-schema
```

```crystal
require "json-schema"
```

## Generate

- `Type.json_schema(openapi : Bool? = nil, refs = nil)` returns a NamedTuple schema for any `JSON::Serializable`, primitive, enum, union, Array, Hash, Tuple.
- Pass `JSON::Schema::Definitions.new(prefix = "#/$defs/")` as `refs` to emit nested types as `$ref`; `refs.resolve` returns the definitions.
- `JSON::Schema.introspect(Type, openapi:, refs:)` works on generic/union types.

## Validate

- `JSON::Schema::Validator.new(schema : JSON::Any)` — standalone schema; only local `#` refs.
- `JSON::Schema::Registry.new` / `.new(other)` (copy) → `#add(schema : JSON::Any | String, uri : String? = nil)` (uses `$id` when uri nil) → `#validator(uri)`; uri may carry `#/json/pointer` or `#anchor` fragment. `#includes?(uri)`.
- `Validator#valid?(value) : Bool`, `#validate(value) : Array(JSON::Schema::Error)`.
- `JSON::Schema::Error`: `instance_location` (JSON Pointer, "" = root), `schema_location` (absolute URI of keyword), `keyword`, `message`; `to_s` → `"/path: message"`.

## Gotchas

- No network: every referenced document must be added first. Unknown `$ref`, bad `pattern`, or non-object/boolean schema → `JSON::Schema::InvalidSchemaError` at `#validator` / `Validator.new`, not at validation time.
- To accept references to the 2020-12 metaschema, register a stand-in: `registry.add(JSON::Any.new(true), "https://json-schema.org/draft/2020-12/schema")`.
- `format` is ignored unless `Registry.new(assert_formats: true)` / `Validator.new(schema, assert_formats: true)` (date-time, date, time, email, uri, uri-reference, uuid, ipv4, ipv6, hostname, regex). `Registry.new(other)` inherits the flag. `unevaluatedItems`, `$dynamicRef` are ignored. `pattern` is PCRE2 (search semantics), not ECMAScript.
- `#add` replaces a document with the same URI and drops compiled nodes; validators built earlier keep their old schemas.
