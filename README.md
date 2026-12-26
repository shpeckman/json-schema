# JSON Schema [![CI](https://github.com/spider-gazelle/json-schema/actions/workflows/ci.yml/badge.svg)](https://github.com/spider-gazelle/json-schema/actions/workflows/ci.yml)

A crystal lang tool for converting JSON serialisable class definitions into the [JSON Schema](https://json-schema.org/) representation.

Output targets JSON Schema 2020-12 (the dialect of OpenAPI 3.1 and MCP). Pass `openapi: true` (e.g. `MyType.json_schema(true)`) for the OpenAPI 3.0 dialect: `nullable` rather than a `null` type, tuples as a single `items` schema and boolean exclusive bounds.

## Installation

```yaml
dependencies:
  json-schema:
    github: spider-gazelle/json-schema
```

## Usage

basic type support

```crystal

require "json-schema"

String.json_schema #=> {type: "string"}

Int32.json_schema #=> {type: "integer", format: "Int32"}

Float32.json_schema #=> {type: "number", format: "Float32"}

Array(String | Int32).json_schema #=> { type: "array", items: { anyOf: [{type: "integer", format: "Int32"}, {type: "string"}] } }

# Works with enums
enum TestEnum
  Option1
  Option2
end

TestEnum.json_schema #=> {type: "string", enum: ["option1", "option2"]}

```

json serialisable support is included too, with deeply nested objects etc.

```crystal

require "json-schema"

class MyType
  include JSON::Serializable

  getter string : String
  getter symbol : Symbol?
  getter time : Time
  getter integer : Int32
  getter union_type : String | Int64 | Bool
end

MyType.json_schema

# outputs

{
  type: "object",
  properties: {
    string:     {type: "string"},
    symbol:     {type: "string"},
    time:       {type: "string", format: "date-time"},
    integer:    {type: "integer", format: "Int32"},
    union_type: {anyOf: [{type: "boolean"}, {type: "integer", format: "Int64"}, {type: "string"}]}
  },
  required: ["string", "time", "integer", "union_type"]
}

```

You can also customize schema output using the `@[JSON::Field]` annotation

```crystal

require "json-schema"

class MyType
  include JSON::Serializable

  # The `EpochConverter` here means the JSON value will actually be an integer
  # so to avoid the output being `type: "string", format: "date-time"` you can
  # supply a type override and custom format string.
  @[JSON::Field(converter: Time::EpochConverter, type: "integer", format: "Int64")]
  getter time : Time

  # or if you just want to provide a custom format
  @[JSON::Field(format: "email")]
  getter email : String
end

```

On a property with several types, each argument applies to the types it concerns: `minimum` to the numbers, `pattern` and `min_length` to the strings. A numeric `format` (`int64`, `double`, …) goes to the numbers, any other to the strings. A `type` replaces all the types of the union.

```crystal
struct Product
  include JSON::Serializable

  @[JSON::Field(min_length: 2, minimum: 1)]
  getter id : String | Int32
end

Product.json_schema
# {type: "object", properties: {id: {anyOf: [{type: "integer", format: "Int32", minimum: 1}, {type: "string", minLength: 2}]}}, required: ["id"]}
```

On a property with one type, `type` replaces the schema of that type, for a converter that writes something else: `type: "string"` on an `Array(String)` gives `{type: "string"}`. The other arguments are kept. A `type` that repeats what the property already is, like `"array"` on an array, changes nothing.

for anything too confusing it falls back to a generic `{ type: "object" }` however this should only happen in some cases where you've inherited generic objects. e.g. `class Me < Hash(String, Int32)` (although this case is handled correctly)

### Referencing nested types

By default nested types are expanded inline wherever they appear. Pass a `JSON::Schema::Definitions` as `refs` and nested `JSON::Serializable` types and enums are emitted as `$ref`s instead, with each definition built once and collected for you. Self referencing types are supported in this mode.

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

refs = JSON::Schema::Definitions.new # $ref prefix defaults to "#/$defs/"
List.json_schema(refs: refs)
# {type: "object", properties: {items: {type: "array", items: {"$ref": "#/$defs/Item"}}, primary: {anyOf: [{"$ref": "#/$defs/Item"}, {type: "null"}]}}, required: ["items"]}

refs.resolve # => {"Item" => {type: "object", properties: {content: {type: "string"}}, required: ["content"]}}

# for an OpenAPI document
refs = JSON::Schema::Definitions.new("#/components/schemas/")
JSON::Schema.introspect(Array(List), openapi: true, refs: refs)
```

Types are named by type rather than by shape, so two enums with the same members are kept as separate definitions. A type that describes itself with `def self.json_schema(openapi : Bool? = nil)` is still referenced, and its definition comes from that method. Definition names only use the characters OpenAPI allows in component names, and the conversion is reversible, so two types can never share a name: `::` becomes `.`, generic and union separators become short escapes (`Page(Api::User)` is `Page-oApi.User-c`), see `JSON::Schema::Definitions.normalise`. A block passed to `Definitions.new` customises the naming, an error is raised if it gives two types the same name. Siblings of a `$ref` (`nullable`, `description`) are ignored by OpenAPI 3.0, so in those cases the reference is wrapped in an `allOf` (with the definition's `type`, which OpenAPI 3.0.3 requires alongside `nullable`).

## Validation

`JSON::Schema::Validator` checks `JSON::Any` values against a JSON Schema (draft 2020-12).

```crystal
validator = JSON::Schema::Validator.new(JSON.parse(%({"type": "object", "required": ["name"]})))
validator.valid?(JSON.parse(%({"name": "x"}))) # => true
validator.validate(JSON.parse("{}")).each { |error| puts error } # => /: Missing required property "name"
```

Schemas that reference each other go in a `JSON::Schema::Registry`. Each document is stored under its `$id`, or under the URI passed to `#add`; relative `$ref`s resolve against it. Nothing is fetched: a `$ref` to an unregistered document raises `JSON::Schema::InvalidSchemaError` when the validator is built.

```crystal
registry = JSON::Schema::Registry.new
registry.add(File.read("common.json"))                          # uses its $id
registry.add(File.read("main.json"), "https://example.com/main.json") # explicit URI
validator = registry.validator("https://example.com/main.json#/$defs/Item")
```

`JSON::Schema::Registry.new(other)` copies the documents of *other*, so a shared base can be extended without changing it.

Each `JSON::Schema::Error` holds the JSON Pointer of the failing value (`instance_location`), the absolute URI of the failing keyword (`schema_location`), the keyword and a message. When no `oneOf`/`anyOf` branch matches, the errors of the closest branch follow the combinator's own error.

### JSON Lines

A validator also checks JSON Lines (JSONL, NDJSON) documents, applying the schema to each line. The source is an `IO` or a `String` holding the document.

```crystal
validator = JSON::Schema::Validator.new(JSON.parse(%({"type": "object", "required": ["name"]})))
source = %({"name": "a"}\n{}\n{"name":\n)

validator.valid_jsonl?(source)                 # => false, stops at the first failing line
validator.validate_jsonl(source).map(&.number) # => [2, 3]
validator.validate_jsonl(source).each { |line| puts line }

# Reads one line at a time and yields valid lines too
validator.each_jsonl(IO::Memory.new(source)) do |line|
  puts line.value if line.valid?
end
```

Each `JSON::Schema::Line` holds the 1-based line `number`, the parsed `value` and the `errors`. A line that is not valid JSON has a `nil` value and one error with the keyword `parse`; the lines after it are still checked. Blank lines are skipped but counted.

#### From types

`JSON::Schema::Validator.new` also takes a type, so records can be written, checked and read back without handling the schema yourself.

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

# The validator is optional. With one, the first record that does not match
# raises JSON::Schema::InvalidLineError and is not written
JSON::Schema.write_jsonl(io, [Person.new("a", 1), Person.new("b")], validator)

validator.each_jsonl(io.rewind, as: Person) do |line|
  if person = line.value
    puts person.name
  else
    STDERR.puts line
  end
end

# One standalone schema per line, nested types under $defs
JSON::Schema.to_jsonl(STDOUT, Person, Array(Int32))
```

A line that matches the schema but can't be deserialized, such as an integer too large for `Int32`, has one error with the keyword `deserialize`. `JSON::Schema.document(Person)` returns the standalone schema as `JSON::Any`.

Properties that are nilable or have a default value are not required, and `JSON::Any` properties accept any value. A property with a default value also accepts `null`, for which `from_json` uses the default.

### Supported keywords

Supported keywords: `$ref`, `$defs`, `$id`, `$anchor`, `type`, `enum`, `const`, `properties`, `patternProperties`, `additionalProperties`, `unevaluatedProperties`, `required`, `dependentRequired`, `dependentSchemas`, `propertyNames`, `minProperties`, `maxProperties`, `prefixItems`, `items`, `additionalItems`, `contains`, `minContains`, `maxContains`, `minItems`, `maxItems`, `uniqueItems`, `unevaluatedItems`, `minimum`, `maximum`, `exclusiveMinimum`, `exclusiveMaximum`, `multipleOf`, `minLength`, `maxLength`, `pattern`, `allOf`, `anyOf`, `oneOf`, `not`, `if`, `then`, `else`, and boolean schemas. `format` is an annotation unless the registry is built with `Registry.new(assert_formats: true)` (or `Validator.new(schema, assert_formats: true)`); then `date-time`, `date`, `time`, `email`, `uri`, `uri-reference`, `uuid`, `ipv4`, `ipv6`, `hostname` and `regex` are checked. Other keywords (`$schema`, `default`, annotations, `$dynamicRef`) are ignored. `pattern` uses PCRE2 with search semantics. Lengths count code points.
