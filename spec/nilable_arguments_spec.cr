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

describe JSON::Schema do
  describe "field arguments of nilable properties" do
    it "apply to the type, the description to the property" do
      schema = properties(NilableArgumentsExample.json_schema)
      null = %({"type": "null"})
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
end
