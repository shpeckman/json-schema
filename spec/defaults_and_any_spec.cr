require "./spec_helper"

private ANY_JSON = %({"any": {}, "maybe": {}, "mixed": {}, "list": {"type": "array", "items": {}}, "map": {"type": "object", "additionalProperties": {}}, "described": {"description": "free form"}})

private def schema_json(schema) : JSON::Any
  JSON.parse(schema.to_json)
end

describe JSON::Schema do
  describe "properties with a default value" do
    it "leaves them out of required" do
      DefaultsExample.json_schema.should eq({
        type:       "object",
        properties: {
          name:  {type: "string"},
          count: {type: "integer", format: "Int32"},
          tags:  {type: "array", items: {type: "string"}},
        },
        required: ["name"],
      })
      DefaultsExample.json_schema(openapi: true)[:required].should eq ["name"]
    end

    it "leaves required out when every property has one" do
      AllDefaultsExample.json_schema.should eq({
        type:       "object",
        properties: {count: {type: "integer", format: "Int32"}},
      })
    end

    it "describes a nested type that requires nothing" do
      nested = {type: "object", properties: {count: {type: "integer", format: "Int32"}}, description: "nested"}
      DescribedNestedExample.json_schema[:properties][:nested].should eq nested
    end

    it "validates and reads records that omit them" do
      validator = JSON::Schema::Validator.new(DefaultsExample)
      lines = [] of JSON::Schema::Line(DefaultsExample)
      validator.each_jsonl(%({"name": "a"}\n{"count": 1}\n{"name": "b", "count": "x"}), as: DefaultsExample) { |line| lines << line }
      lines.map(&.valid?).should eq [true, false, false]
      lines[0].value.try(&.count).should eq 3
    end
  end

  describe "JSON::Any" do
    it "accepts anything, alone and in unions" do
      schema = schema_json(AnyExample.json_schema)
      schema["properties"].should eq JSON.parse(ANY_JSON)
      schema["required"].should eq JSON.parse(%(["any", "mixed", "list", "map"]))
      schema_json(JSON::Schema.introspect(JSON::Any)).should eq JSON.parse("{}")
    end

    it "accepts anything in OpenAPI schemas" do
      schema_json(AnyExample.json_schema(openapi: true))["properties"].should eq JSON.parse(ANY_JSON)
    end

    it "validates, writes and reads records with any value" do
      validator = JSON::Schema::Validator.new(AnyExample)
      source = [%(1), %("a"), %(null), %([1]), %({"b": true})].join('\n') do |value|
        %({"any": #{value}, "maybe": #{value}, "mixed": #{value}, "list": [#{value}], "map": {"k": #{value}}})
      end
      records = [] of AnyExample
      validator.each_jsonl(source, as: AnyExample) do |line|
        line.errors.should be_empty
        line.value.try { |record| records << record }
      end
      records.size.should eq 5

      io = IO::Memory.new
      JSON::Schema.write_jsonl(io, records, validator)
      io.to_s.lines.size.should eq 5
    end
  end
end
