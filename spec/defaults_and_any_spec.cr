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
          count: {anyOf: { {type: "integer", format: "Int32"}, {type: "null"} }},
          tags:  {anyOf: { {type: "array", items: {type: "string"}}, {type: "null"} }},
        },
        required: ["name"],
      })
      DefaultsExample.json_schema(openapi: true)[:required].should eq ["name"]
    end

    it "leaves required out when every property has one" do
      AllDefaultsExample.json_schema.should eq({
        type:       "object",
        properties: {count: {anyOf: { {type: "integer", format: "Int32"}, {type: "null"} }}},
      })
    end

    it "describes a nested type that requires nothing" do
      nested = {type: "object", properties: {count: {anyOf: { {type: "integer", format: "Int32"}, {type: "null"} }}}, description: "nested"}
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

  describe "null for a property with a default value" do
    names = %w(count flag mixed kind number time nested any optional)

    it "is part of the schema, next to the field's arguments" do
      properties = schema_json(NullDefaultsExample.json_schema)["properties"]
      properties["count"].should eq JSON.parse(%({"anyOf": [{"type": "integer", "format": "Int32", "minimum": 1}, {"type": "null"}], "description": "how many"}))
      properties["mixed"]["anyOf"].as_a.map(&.["type"].as_s).sort!.should eq %w(integer null string)
      properties["number"].should eq JSON.parse(%({"enum": [0, 1, null]}))
      properties["time"].should eq JSON.parse(%({"anyOf": [{"type": "integer", "format": "Int64"}, {"type": "null"}]}))
      properties["nested"]["description"].should eq "nested"
      properties["any"].should eq JSON.parse("{}")
      properties["optional"].should eq JSON.parse(%({"anyOf": [{"type": "integer", "format": "Int32"}, {"type": "null"}]}))
    end

    it "is nullable in OpenAPI schemas" do
      refs = JSON::Schema::Definitions.new("#/components/schemas/")
      [NullDefaultsExample.json_schema(openapi: true), NullDefaultsExample.json_schema(openapi: true, refs: refs)].each do |schema|
        properties = schema_json(schema)["properties"]
        properties["count"].should eq JSON.parse(%({"type": "integer", "format": "Int32", "minimum": 1, "description": "how many", "nullable": true}))
        properties["mixed"]["anyOf"].as_a.each(&.["nullable"].should(eq(true)))
        properties["number"].should eq JSON.parse(%({"enum": [0, 1, null]}))
        %w(flag kind time nested optional).each { |name| properties[name]["nullable"].should eq true }
      end
    end

    it "validates and reads as the default" do
      validator = JSON::Schema::Validator.new(NullDefaultsExample)
      default = NullDefaultsExample.from_json("{}")
      names.each do |name|
        validator.each_jsonl(%({"#{name}": null}), as: NullDefaultsExample) do |line|
          line.errors.should be_empty
          record = line.value.should_not be_nil
          record.should eq default unless name == "optional"
        end
      end
    end

    it "keeps rejecting other mismatches" do
      validator = JSON::Schema::Validator.new(NullDefaultsExample)
      [%({"count": 0}), %({"count": "x"}), %({"flag": 1}), %({"kind": "nope"}), %({"number": 7}), %({"time": "x"})].each do |record|
        validator.valid?(JSON.parse(record)).should be_false
      end
      JSON::Schema::Validator.new(DefaultsExample).valid?(JSON.parse(%({"name": null}))).should be_false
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
