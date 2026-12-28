---
title: Generating schemas
description: Type mappings, field annotations, OpenAPI, definitions and standalone documents
tags: [schemas, openapi]
---

# Generating schemas

`json-schema` converts Crystal types into JSON Schema 2020-12, the dialect used by OpenAPI 3.1 and MCP. Pass `openapi: true` (or `true` to `.json_schema`) for the OpenAPI 3.0 dialect: `nullable` instead of a `null` type, tuples as a single `items` schema and boolean exclusive bounds.

## Types

```crystal
require "json-schema"

String.json_schema  # => {type: "string"}
Int32.json_schema   # => {type: "integer", format: "Int32"}
Float32.json_schema # => {type: "number", format: "Float32"}

Array(String | Int32).json_schema
# => {type: "array", items: {anyOf: [
#      {type: "integer", format: "Int32"},
#      {type: "string"}
#    ]}}

enum TestEnum
  Option1
  Option2
end

TestEnum.json_schema # => {type: "string", enum: ["option1", "option2"]}
```

`JSON::Serializable` classes and structs become object schemas, including nested objects:

```crystal
class MyType
  include JSON::Serializable

  getter string : String
  getter symbol : Symbol?
  getter time : Time
  getter integer : Int32
  getter union_type : String | Int64 | Bool
end

MyType.json_schema
# {
#   type: "object",
#   properties: {
#     string: {type: "string"},
#     symbol: {type: "string"},
#     time: {type: "string", format: "date-time"},
#     integer: {type: "integer", format: "Int32"},
#     union_type: {anyOf: [
#       {type: "boolean"},
#       {type: "integer", format: "Int64"},
#       {type: "string"}
#     ]}
#   },
#   required: ["string", "time", "integer", "union_type"]
# }
```

Nilable properties and properties with defaults are not required. A property with a default also accepts `null`, matching `from_json`. `JSON::Any`, alone or in a union, becomes `{}` and accepts any value.

Unsupported inherited generic objects can fall back to `{type: "object"}`.

## Field annotations

Use `@[JSON::Field]` to customize generated schemas:

```crystal
class Account
  include JSON::Serializable

  # The converter writes an integer, so override Time's usual string schema.
  @[JSON::Field(converter: Time::EpochConverter, type: "integer", format: "Int64")]
  getter created_at : Time

  @[JSON::Field(format: "email")]
  getter email : String
end
```

On a union property, each argument applies to the members it concerns: `minimum` to numbers, `pattern` and `min_length` to strings. A numeric `format` (`int64`, `double`, …) applies to numbers; other formats apply to strings. A `type` replaces all union members.

```crystal
struct Product
  include JSON::Serializable

  @[JSON::Field(min_length: 2, minimum: 1)]
  getter id : String | Int32
end

Product.json_schema
# {
#   type: "object",
#   properties: {
#     id: {anyOf: [
#       {type: "integer", format: "Int32", minimum: 1},
#       {type: "string", minLength: 2}
#     ]}
#   },
#   required: ["id"]
# }
```

On a property with one type, `type` replaces that type's whole schema, including a `$ref`, while keeping the other arguments. This is useful when a converter writes a different representation. A `type` that repeats an existing array, object or enum type changes nothing; enums with converters ignore it. `description` remains on the property.

## Definitions and references

Nested types are expanded inline by default. Pass `JSON::Schema::Definitions` as `refs` to emit nested `JSON::Serializable` types and enums as `$ref`s and build each definition once. This mode also supports self-referencing types.

```crystal
struct Item
  include JSON::Serializable
  getter content : String
end

struct List
  include JSON::Serializable
  getter items : Array(Item)
  getter primary : Item?
end

refs = JSON::Schema::Definitions.new # Default prefix: "#/$defs/"
List.json_schema(refs: refs)
# {
#   type: "object",
#   properties: {
#     items: {type: "array", items: {"$ref": "#/$defs/Item"}},
#     primary: {anyOf: [{"$ref": "#/$defs/Item"}, {type: "null"}]}
#   },
#   required: ["items"]
# }

refs.resolve
# => {"Item" => {
#      type: "object",
#      properties: {content: {type: "string"}},
#      required: ["content"]
#    }}
```

For OpenAPI component names, choose a different prefix:

```crystal
refs = JSON::Schema::Definitions.new("#/components/schemas/")
JSON::Schema.introspect(Array(List), openapi: true, refs: refs)
```

`JSON::Schema.introspect` also accepts generic and union types.

Types are named by type rather than shape, so enums with identical members remain separate definitions. A custom `def self.json_schema(openapi : Bool? = nil)` is referenced too, and its definition comes from that method.

Names use only characters allowed in OpenAPI component names. The conversion is reversible: `::` becomes `.`, while generic and union separators become short escapes (`Page(Api::User)` becomes `Page-oApi.User-c`). See `JSON::Schema::Definitions.normalise`. Pass a block to `Definitions.new` to customize naming; duplicate names raise an error.

OpenAPI 3.0 ignores siblings of `$ref`, such as `nullable` and `description`. Those references are wrapped in `allOf`, with the definition's `type` included where OpenAPI 3.0.3 requires it alongside `nullable`.

## Standalone documents

`JSON::Schema.document(Type)` returns a standalone `JSON::Any` schema with nested types under `$defs`. `JSON::Schema.to_jsonl(io, *types)` writes one standalone schema per line.
