# json-schema

Crystal shard that generates JSON Schemas from Crystal types and validates `JSON::Any` values and JSON Lines documents.

## Documentation

- [Schema generation](guides/generation.md): dialects, annotations, definitions and generated-type behavior
- [Validation](guides/validation.md): registries, errors, JSONL, formats and supported keywords

## Development

```sh
shards install
crystal spec
```

Keep generated schemas aligned with what `JSON::Serializable` reads and writes. Update the relevant guide when changing public behavior.
