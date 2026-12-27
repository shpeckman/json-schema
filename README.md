# JSON Schema [![CI](https://github.com/spider-gazelle/json-schema/actions/workflows/ci.yml/badge.svg)](https://github.com/spider-gazelle/json-schema/actions/workflows/ci.yml)

Generate JSON Schemas from Crystal types and validate `JSON::Any` values and JSON Lines documents. Output targets JSON Schema 2020-12, with an OpenAPI 3.0 mode.

## Installation

```yaml
dependencies:
  json-schema:
    github: spider-gazelle/json-schema
```

## Quick start

```crystal
require "json-schema"

struct Person
  include JSON::Serializable
  getter name : String
  getter age : Int32?
end

Person.json_schema
# => {type: "object", properties: {...}, required: ["name"]}

validator = JSON::Schema::Validator.new(Person)
validator.valid?(JSON.parse(%({"name": "Ada"}))) # => true
```

## Guides

- [Generating schemas](guides/generation.md): type mappings, field annotations, OpenAPI, definitions and standalone documents
- [Validating values and JSON Lines](guides/validation.md): registries, errors, typed records and supported keywords
