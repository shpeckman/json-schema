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
- `JSON::Schema.document(Type) : JSON::Any` — standalone schema, nested types under `$defs`. `JSON::Schema.to_jsonl(io, *types)` writes one per line.

## Validate

- `JSON::Schema::Validator.new(schema : JSON::Any)` — standalone schema; only local `#` refs. `Validator.new(Type)` uses `JSON::Schema.document(Type)`.
- `JSON::Schema::Registry.new` / `.new(other)` (copy) → `#add(schema : JSON::Any | String, uri : String? = nil)` (uses `$id` when uri nil) → `#validator(uri)`; uri may carry `#/json/pointer` or `#anchor` fragment. `#includes?(uri)`.
- `Validator#valid?(value) : Bool`, `#validate(value) : Array(JSON::Schema::Error)`.
- JSONL, schema applied per line, source `IO | String` (content, not path): `Validator#each_jsonl(source, & : JSON::Schema::Line(JSON::Any) ->)` (streams, yields valid lines too), `#validate_jsonl(source) : Array(JSON::Schema::Line(JSON::Any))` (failing lines only), `#valid_jsonl?(source) : Bool` (stops at first failure).
- Typed JSONL: `Validator#each_jsonl(source, as: Type, & : JSON::Schema::Line(Type) ->)` validates, then deserializes. `JSON::Schema.write_jsonl(io, records : Enumerable, validator : Validator? = nil)`; with a validator, raises `JSON::Schema::InvalidLineError` (`#line`) before writing the first mismatch.
- `JSON::Schema::Line(T)`: `number` (1-based), `value : T?`, `errors`, `valid?`; `to_s` → `"line 2: /path: message"`, one row per error.
- `JSON::Schema::Error`: `instance_location` (JSON Pointer, "" = root), `schema_location` (absolute URI of keyword), `keyword`, `message`; `to_s` → `"/path: message"`.

## Gotchas

- No network: every referenced document must be added first. Unknown `$ref`, bad `pattern`, or non-object/boolean schema → `JSON::Schema::InvalidSchemaError` at `#validator` / `Validator.new`, not at validation time.
- To accept references to the 2020-12 metaschema, register a stand-in: `registry.add(JSON::Any.new(true), "https://json-schema.org/draft/2020-12/schema")`.
- `format` is ignored unless `Registry.new(assert_formats: true)` / `Validator.new(schema, assert_formats: true)` (date-time, date, time, email, uri, uri-reference, uuid, ipv4, ipv6, hostname, regex). `Registry.new(other)` inherits the flag. `unevaluatedItems`, `$dynamicRef` are ignored. `pattern` is PCRE2 (search semantics), not ECMAScript.
- JSONL: malformed lines don't raise; they give `value` nil and one error with keyword `"parse"`, empty `schema_location`. Blank lines are skipped but counted. Typed reads: schema-valid but undeserializable lines (Int32 overflow, bad date) give keyword `"deserialize"`.
- Generated schemas leave nilable properties and those with a default value out of `required`; `JSON::Any`, alone or in a union, becomes `{}` (accepts anything). Properties with a default also accept `null` (`anyOf` with `null`, `nullable` for OpenAPI), as `from_json` does.
- `@[JSON::Field]` arguments on a union property apply to the members they concern (`minimum` → numbers, `pattern`/`min_length` → strings, `format` → numbers if numeric, else strings); `type` replaces all members (on a property with one type: its whole schema, `$ref` included, keeping the other arguments, unless `type` repeats what an array, object or enum already is; enums with a converter ignore it); `description` stays on the property.
- `#add` replaces a document with the same URI and drops compiled nodes; validators built earlier keep their old schemas.
