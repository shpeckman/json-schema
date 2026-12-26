require "./spec_helper"

private def properties(schema) : JSON::Any
  JSON.parse(schema.to_json)["properties"]
end

# members of an `anyOf` follow the order of the union, which carries no meaning
private def members(property : JSON::Any) : Set(JSON::Any)
  property["anyOf"].as_a.to_set
end

private def any_of(*schemas : String) : Set(JSON::Any)
  schemas.map { |schema| JSON.parse(schema) }.to_set
end

private def null : String
  %({"type": "null"})
end

describe JSON::Schema do
  describe "field arguments of nilable properties" do
    it "apply to the type, the description to the property" do
      schema = properties(NilableArgumentsExample.json_schema)
      members(schema["count"]).should eq any_of(%({"type": "integer", "format": "Int32", "minimum": 1}), null)
      schema["count"]["description"].should eq "how many"
      members(schema["name"]).should eq any_of(%({"type": "string", "pattern": "^a", "minLength": 2}), null)
      members(schema["time"]).should eq any_of(%({"type": "integer", "format": "Int64"}), null)
      schema["number"].should eq JSON.parse(%({"enum": [0, 1, null]}))
      schema["nested"]["description"].should eq "nested"
      members(schema["mixed"]).should eq any_of(%({"type": "string"}), %({"type": "integer", "format": "Int32"}), null)
      schema["mixed"]["description"].should eq "either"
    end

    it "apply next to references" do
      refs = JSON::Schema::Definitions.new
      nested = properties(NilableArgumentsExample.json_schema(refs: refs))["nested"]
      members(nested).should eq any_of(%({"$ref": "#/$defs/AllDefaultsExample"}), %({"type": "null"}))
      nested["description"].should eq "nested"
    end

    it "apply in OpenAPI schemas" do
      schema = properties(NilableArgumentsExample.json_schema(openapi: true))
      schema["count"].should eq JSON.parse(%({"type": "integer", "format": "Int32", "minimum": 1, "description": "how many", "nullable": true}))
      schema["time"].should eq JSON.parse(%({"type": "integer", "format": "Int64", "nullable": true}))
      schema["number"].should eq JSON.parse(%({"enum": [0, 1, null]}))
    end

    it "validates, reads and writes what from_json accepts" do
      validator = JSON::Schema::Validator.new(NilableArgumentsExample)
      source = %({"count":1,"name":"ab","time":5,"number":1,"nested":{"count":2},"mixed":"x"}\n)
      records = [] of NilableArgumentsExample
      validator.each_jsonl(source + %({}\n{"count":null,"name":null,"time":null,"number":null,"nested":null,"mixed":null}), as: NilableArgumentsExample) do |line|
        line.errors.should be_empty
        line.value.try { |record| records << record }
      end
      records.size.should eq 3
      records[0].time.should eq Time.unix(5)
      records[0].number.should eq TestEnum.from_value(1)

      io = IO::Memory.new
      JSON::Schema.write_jsonl(io, records, validator)
      io.to_s.should eq source + "{}\n{}\n"
    end

    it "rejects values outside of them" do
      validator = JSON::Schema::Validator.new(NilableArgumentsExample)
      [%({"count": 0}), %({"name": "a"}), %({"name": "bb"}), %({"time": "2020-01-01T00:00:00Z"}), %({"number": 7})].each do |record|
        validator.valid?(JSON.parse(record)).should be_false
      end
    end
  end

  describe "field arguments of properties with several types" do
    it "apply to the types they constrain" do
      schema = properties(UnionArgumentsExample.json_schema)
      members(schema["id"]).should eq any_of(%({"type": "string", "pattern": "^a", "minLength": 2}), %({"type": "integer", "format": "Int32", "minimum": 1}))
      schema["id"]["description"].should eq "name or number"
      members(schema["optional"]).should eq any_of(%({"type": "string", "minLength": 2}), %({"type": "integer", "format": "Int32", "minimum": 1}), null)
      members(schema["fallback"]).should eq any_of(%({"type": "string"}), %({"type": "integer", "format": "Int32", "minimum": 1}), null)
      members(schema["bounded"]).should eq any_of(%({"type": "integer", "format": "Int32", "exclusiveMinimum": 0, "maximum": 9}), %({"type": "number", "format": "Float64", "exclusiveMinimum": 0, "maximum": 9}), null)
    end

    it "apply a format to the kind of type it describes" do
      schema = properties(UnionArgumentsExample.json_schema)
      members(schema["contact"]).should eq any_of(%({"type": "string", "format": "email"}), %({"type": "integer", "format": "Int32"}), null)
      members(schema["size"]).should eq any_of(%({"type": "string"}), %({"type": "integer", "format": "int64"}), null)
      members(schema["day"]).should eq any_of(%({"type": "string", "format": "date"}), %({"type": "boolean"}), null)
    end

    it "replace the types when they include one" do
      schema = properties(UnionArgumentsExample.json_schema)
      schema["typed"].should eq JSON.parse(%({"type": "integer", "minimum": 1, "description": "seconds"}))
      members(schema["typed_optional"]).should eq any_of(%({"type": "integer", "minimum": 1}), null)
      schema["typed_optional"]["description"].should eq "seconds"
    end

    it "are kept next to JSON::Any" do
      schema = JSON.parse(%({"minimum": 1, "description": "free form"}))
      properties(UnionArgumentsExample.json_schema)["anything"].should eq schema
      properties(UnionArgumentsExample.json_schema(openapi: true))["anything"].should eq schema
    end

    it "apply next to references" do
      refs = JSON::Schema::Definitions.new
      members(properties(UnionArgumentsExample.json_schema(refs: refs))["reference"]).should eq any_of(%({"$ref": "#/$defs/AllDefaultsExample"}), %({"type": "string", "minLength": 2}), null)
    end

    it "apply in OpenAPI schemas" do
      schema = properties(UnionArgumentsExample.json_schema(openapi: true))
      members(schema["id"]).should eq any_of(%({"type": "string", "pattern": "^a", "minLength": 2}), %({"type": "integer", "format": "Int32", "minimum": 1}))
      members(schema["optional"]).should eq any_of(%({"type": "string", "minLength": 2, "nullable": true}), %({"type": "integer", "format": "Int32", "minimum": 1, "nullable": true}))
      members(schema["bounded"]).should eq any_of(%({"type": "integer", "format": "Int32", "minimum": 0, "exclusiveMinimum": true, "maximum": 9, "nullable": true}), %({"type": "number", "format": "Float64", "minimum": 0, "exclusiveMinimum": true, "maximum": 9, "nullable": true}))
      members(schema["contact"]).should eq any_of(%({"type": "string", "format": "email", "nullable": true}), %({"type": "integer", "format": "Int32", "nullable": true}))
      schema["typed_optional"].should eq JSON.parse(%({"type": "integer", "minimum": 1, "nullable": true, "description": "seconds"}))
    end

    it "decide what validates" do
      validator = JSON::Schema::Validator.new(UnionArgumentsExample)
      [%("ab"), %(1)].each { |id| validator.valid?(JSON.parse(%({"id": #{id}, "typed": 1}))).should be_true }
      [%("a"), %("bb"), %(0), %(null), %(true)].each { |id| validator.valid?(JSON.parse(%({"id": #{id}, "typed": 1}))).should be_false }
      [%("ab"), %(0), %(null)].each { |typed| validator.valid?(JSON.parse(%({"id": 1, "typed": #{typed}}))).should be_false }
      validator.valid?(JSON.parse(%({"id": 1, "typed": 1, "optional": null, "fallback": null, "typed_optional": null, "anything": null}))).should be_true
    end
  end
end

describe "a type argument on a property with one type" do
  it "keeps the constraints and drops the format of the replaced type" do
    schema = properties(TypeOverrideExample.json_schema)
    schema["time"].should eq JSON.parse(%({"type": "integer", "minimum": 0}))
    schema["number"].should eq JSON.parse(%({"type": "string", "pattern": "^[0-9]+$", "maxLength": 3, "description": "digits"}))
    members(schema["optional"]).should eq any_of(%({"type": "integer", "exclusiveMinimum": 0}), null)
  end

  it "keeps the format when the type stays the same" do
    members(properties(TypeOverrideExample.json_schema)["count"]).should eq any_of(%({"type": "integer", "format": "Int32", "minimum": 1}), null)
  end

  it "applies in OpenAPI schemas" do
    schema = properties(TypeOverrideExample.json_schema(openapi: true))
    schema["time"].should eq JSON.parse(%({"type": "integer", "minimum": 0}))
    schema["optional"].should eq JSON.parse(%({"type": "integer", "minimum": 0, "exclusiveMinimum": true, "nullable": true}))
    schema["count"].should eq JSON.parse(%({"type": "integer", "format": "Int32", "minimum": 1, "nullable": true}))
  end

  it "decides what validates" do
    validator = JSON::Schema::Validator.new(TypeOverrideExample)
    validator.valid?(JSON.parse(%({"time": 0, "number": "12", "optional": 1, "count": null}))).should be_true
    [%("time": -1, "number": "12"), %("time": "2026-01-01T00:00:00Z", "number": "12"), %("time": 0, "number": 12), %("time": 0, "number": "a"), %("time": 0, "number": "1234"), %("time": 0, "number": "1", "optional": 0)].each do |fields|
      validator.valid?(JSON.parse("{#{fields}}")).should be_false
    end
  end
end

describe "a type argument on a property with a structured type" do
  it "replaces the schema and keeps the constraints" do
    schema = properties(StructureOverrideExample.json_schema)
    schema["tags"].should eq JSON.parse(%({"type": "string", "pattern": "^[a-z,]+$", "description": "comma separated"}))
    members(schema["optional"]).should eq any_of(%({"type": "string", "minLength": 1}), null)
  end

  it "replaces sets, tuples, hashes, enums and nested types" do
    schema = properties(StructureReplacedExample.json_schema)
    {"set", "tuple", "hash", "named"}.each do |key|
      schema[key].should eq JSON.parse(%({"type": "string"}))
    end
    schema["nested"].should eq JSON.parse(%({"type": "string", "format": "uri"}))
    members(schema["optional"]).should eq any_of(%({"type": "integer"}), null)
    schema["optional"]["description"].should eq "id"
    schema["level"].should eq JSON.parse(%({"type": "integer", "minimum": 0}))
  end

  it "replaces references, leaving the type undefined" do
    {nil, true}.each do |openapi|
      refs = JSON::Schema::Definitions.new
      schema = properties(StructureReplacedExample.json_schema(openapi, refs))
      schema["nested"].should eq JSON.parse(%({"type": "string", "format": "uri"}))
      refs.resolve.should be_empty
    end
  end

  it "applies in OpenAPI schemas" do
    schema = properties(StructureOverrideExample.json_schema(openapi: true))
    schema["optional"].should eq JSON.parse(%({"type": "string", "minLength": 1, "nullable": true}))
    properties(StructureReplacedExample.json_schema(openapi: true))["optional"].should eq JSON.parse(%({"type": "integer", "nullable": true, "description": "id"}))
  end

  it "keeps the schema when the type stays the same" do
    schema = properties(StructureKeptExample.json_schema)
    schema["list"].should eq JSON.parse(Array(Int32).json_schema.to_json)
    schema["level"].should eq JSON.parse(TestEnum.json_schema.to_json)
    schema["nested"].should eq JSON.parse(OverriddenNested.json_schema.to_json)

    refs = JSON::Schema::Definitions.new
    properties(StructureKeptExample.json_schema(refs: refs))["nested"].should eq JSON.parse(%({"$ref": "#/$defs/OverriddenNested"}))
  end

  it "validates what the converter reads and writes" do
    validator = JSON::Schema::Validator.new(StructureOverrideExample)
    json = %({"tags":"a,b","optional":"c"})
    validator.valid?(JSON.parse(json)).should be_true
    record = StructureOverrideExample.from_json(json)
    record.tags.should eq ["a", "b"]
    JSON.parse(record.to_json)["tags"].should eq "a,b"
    validator.valid?(JSON.parse(%({"tags":["a","b"]}))).should be_false
  end
end
