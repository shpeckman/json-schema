require "./spec_helper"

private def validator(schema : String) : JSON::Schema::Validator
  JSON::Schema::Validator.new(JSON.parse(schema))
end

private def json(text : String) : JSON::Any
  JSON.parse(text)
end

describe JSON::Schema::Validator do
  it "checks types" do
    v = validator(%({"type": ["integer", "null"]}))
    v.valid?(json("3")).should be_true
    v.valid?(json("3.0")).should be_true
    v.valid?(json("null")).should be_true
    v.valid?(json("3.5")).should be_false
    v.valid?(json(%("x"))).should be_false
  end

  it "checks enum and const with numeric equality" do
    validator(%({"enum": [1, "a", [true]]})).valid?(json("1.0")).should be_true
    validator(%({"enum": [1, "a", [true]]})).valid?(json("[true]")).should be_true
    validator(%({"const": {"a": 1}})).valid?(json(%({"a": 2}))).should be_false
  end

  it "reports locations for object keywords" do
    v = validator(%({"properties": {"a": {"minimum": 2}}, "required": ["b"], "additionalProperties": false}))
    errors = v.validate(json(%({"a": 1, "c": true})))
    errors.map { |e| {e.instance_location, e.keyword} }.should eq([
      {"/a", "minimum"}, {"/c", "additionalProperties"}, {"", "required"},
    ])
  end

  it "applies patternProperties and propertyNames" do
    v = validator(%({"patternProperties": {"^x_": {"type": "string"}}, "additionalProperties": false,
                     "propertyNames": {"maxLength": 4}}))
    v.valid?(json(%({"x_a": "s"}))).should be_true
    v.valid?(json(%({"x_a": 1}))).should be_false
    v.valid?(json(%({"x_abc": "s"}))).should be_false
    v.valid?(json(%({"y": "s"}))).should be_false
  end

  it "checks arrays" do
    v = validator(%({"prefixItems": [{"type": "string"}], "items": {"type": "integer"},
                     "minItems": 2, "uniqueItems": true, "contains": {"const": 5}}))
    v.valid?(json(%(["a", 5]))).should be_true
    v.valid?(json(%(["a", "b"]))).should be_false
    v.valid?(json(%(["a"]))).should be_false
    v.valid?(json(%(["a", 5, 5]))).should be_false
    v.valid?(json(%(["a", 4]))).should be_false
  end

  it "checks strings and numbers" do
    validator(%({"minLength": 2, "maxLength": 3})).valid?(json(%("éé"))).should be_true
    validator(%({"pattern": "b+"})).valid?(json(%("abc"))).should be_true
    validator(%({"pattern": "^b"})).valid?(json(%("abc"))).should be_false
    validator(%({"exclusiveMinimum": 0, "multipleOf": 0.1})).valid?(json("0.3")).should be_true
    validator(%({"exclusiveMinimum": 0})).valid?(json("0")).should be_false
  end

  it "applies combinators" do
    v = validator(%({"oneOf": [{"type": "integer"}, {"minimum": 2}]}))
    v.valid?(json("1")).should be_true
    v.valid?(json("2.5")).should be_true
    v.valid?(json("3")).should be_false
    validator(%({"anyOf": [{"type": "string"}, {"type": "null"}]})).valid?(json("1")).should be_false
    validator(%({"not": {"type": "string"}})).valid?(json(%("a"))).should be_false
    validator(%({"allOf": [{"minimum": 1}, {"maximum": 3}]})).valid?(json("4")).should be_false
  end

  it "applies if/then/else" do
    v = validator(%({"if": {"properties": {"k": {"const": "a"}}}, "then": {"required": ["a"]}, "else": {"required": ["b"]}}))
    v.valid?(json(%({"k": "a", "a": 1}))).should be_true
    v.valid?(json(%({"k": "a", "b": 1}))).should be_false
    v.valid?(json(%({"k": "z", "b": 1}))).should be_true
  end

  it "reports the closest oneOf branch" do
    v = validator(%({"oneOf": [
      {"properties": {"kind": {"const": "a"}, "x": {"type": "string"}}, "required": ["kind", "x"]},
      {"properties": {"kind": {"const": "b"}, "y": {"type": "string"}}, "required": ["kind", "y"]}
    ]}))
    errors = v.validate(json(%({"kind": "b"})))
    errors.map(&.keyword).should eq(["oneOf", "required"])
    errors.last.schema_location.should eq("urn:json-schema:root#/oneOf/1/required")
  end

  it "reports the branch whose discriminator matches over one with fewer errors" do
    v = validator(%({"oneOf": [
      {"properties": {"kind": {"const": "a"}}},
      {"properties": {"kind": {"const": "b"}, "y": {"type": "string"}, "z": {"type": "string"}}}
    ]}))
    errors = v.validate(json(%({"kind": "b", "y": 1, "z": 2})))
    errors.map(&.instance_location).should eq(["", "/y", "/z"])
  end

  it "reports no branch errors when every branch is meant for other values" do
    v = validator(%({"oneOf": [
      {"properties": {"kind": {"const": "a"}}},
      {"properties": {"kind": {"const": "b"}}}
    ]}))
    errors = v.validate(json(%({"kind": "c"})))
    errors.map(&.message).should eq(["Does not match any allowed schema"])
  end

  it "tracks unevaluatedProperties through applicators" do
    v = validator(%({"allOf": [{"properties": {"a": true}}],
                     "oneOf": [{"properties": {"b": true}}, {"properties": {"c": true}, "required": ["c"]}],
                     "unevaluatedProperties": false}))
    v.valid?(json(%({"a": 1, "b": 2}))).should be_true
    v.valid?(json(%({"a": 1, "d": 2}))).should be_false
    v.validate(json(%({"d": 2}))).map(&.instance_location).should eq(["/d"])
  end

  it "tracks unevaluatedItems through applicators" do
    v = validator(%({"$defs": {"pair": {"prefixItems": [true, true]}},
                     "$ref": "#/$defs/pair",
                     "anyOf": [{"prefixItems": [true, true, {"type": "string"}]}, true],
                     "if": {"minItems": 5}, "then": {"items": true},
                     "contains": {"const": 7},
                     "unevaluatedItems": {"type": "boolean"}}))
    v.valid?(json(%([1, 7]))).should be_true
    v.valid?(json(%([1, 7, "a", true]))).should be_true
    v.valid?(json(%([1, 2, "a", 7]))).should be_true
    v.valid?(json(%([1, 7, "a", 4]))).should be_false
    v.valid?(json(%([7, 2, 3, 4, 5]))).should be_true

    error = v.validate(json(%([1, 7, 3]))).first
    error.instance_location.should eq("/2")
    error.schema_location.should end_with("#/unevaluatedItems")
    error.message.should eq("Item 2 is not allowed")
  end

  it "keeps unevaluatedItems of nested arrays and failed branches apart" do
    v = validator(%({"prefixItems": [{"items": true}], "unevaluatedItems": false}))
    v.valid?(json(%([[1, 2, 3]]))).should be_true
    v.valid?(json(%([[1, 2, 3], 4]))).should be_false

    v = validator(%({"anyOf": [{"items": {"type": "string"}}, {"prefixItems": [true]}], "unevaluatedItems": false}))
    v.valid?(json(%(["a", "b"]))).should be_true
    v.valid?(json(%([1, "b"]))).should be_false

    v = validator(%({"allOf": [{"prefixItems": [true], "unevaluatedItems": true}], "unevaluatedItems": false}))
    v.valid?(json(%([1, 2, 3]))).should be_true
  end

  it "applies dependentSchemas when the property is present" do
    v = validator(%({"properties": {"card": true},
                     "dependentSchemas": {"card": {"properties": {"address": {"type": "string"}}, "required": ["address"]}},
                     "unevaluatedProperties": false}))
    v.valid?(json("{}")).should be_true
    v.valid?(json("[]")).should be_true
    v.valid?(json(%({"card": 1, "address": "x"}))).should be_true
    v.valid?(json(%({"address": "x"}))).should be_false
    v.valid?(json(%({"card": 1}))).should be_false
    v.validate(json(%({"card": 1, "address": 2}))).map(&.instance_location).should eq(["/address"])
  end

  it "resolves local refs, anchors and recursion" do
    v = validator(%({"$defs": {"node": {"$anchor": "node", "type": "object",
                       "properties": {"next": {"$ref": "#node"}, "v": {"$ref": "#/$defs/num"}}},
                     "num": {"type": "number"}}, "$ref": "#/$defs/node"}))
    v.valid?(json(%({"v": 1, "next": {"v": 2, "next": {}}}))).should be_true
    v.validate(json(%({"next": {"v": "x"}}))).first.instance_location.should eq("/next/v")
  end

  it "rejects boolean false schemas" do
    validator("false").valid?(json("1")).should be_false
    validator("true").valid?(json("1")).should be_true
  end

  it "raises on unknown references and invalid patterns" do
    expect_raises(JSON::Schema::InvalidSchemaError) { validator(%({"$ref": "other.json"})) }
    expect_raises(JSON::Schema::InvalidSchemaError) { validator(%({"$ref": "#/$defs/missing"})) }
    expect_raises(JSON::Schema::InvalidSchemaError) { validator(%q<{"pattern": "("}>) }
  end
end

describe JSON::Schema::Registry do
  it "resolves relative refs between documents" do
    registry = JSON::Schema::Registry.new
    registry.add(%({"$id": "https://example.com/s/common.json", "$defs": {"id": {"type": "string", "minLength": 1}}}))
    registry.add(%({"$id": "https://example.com/s/main.json", "properties": {"id": {"$ref": "common.json#/$defs/id"}}}))
    v = registry.validator("https://example.com/s/main.json")
    v.valid?(json(%({"id": "a"}))).should be_true
    v.validate(json(%({"id": ""}))).first.schema_location.should eq("https://example.com/s/common.json#/$defs/id/minLength")
  end

  it "registers documents under an alias uri" do
    registry = JSON::Schema::Registry.new
    registry.add(%({"type": "integer"}), "https://example.com/alias.json")
    registry.includes?("https://example.com/alias.json#/x").should be_true
    registry.validator("https://example.com/alias.json").valid?(json("1")).should be_true
  end

  it "registers embedded $id resources" do
    registry = JSON::Schema::Registry.new
    registry.add(%({"$id": "https://example.com/root.json", "$defs": {"inner": {"$id": "inner.json", "type": "null"}}}))
    registry.validator("https://example.com/inner.json").valid?(json("null")).should be_true
  end

  it "copies documents from another registry" do
    base = JSON::Schema::Registry.new.add(%({"type": "string"}), "https://example.com/a.json")
    copy = JSON::Schema::Registry.new(base).add(%({"$ref": "a.json"}), "https://example.com/b.json")
    copy.validator("https://example.com/b.json").valid?(json("1")).should be_false
    base.includes?("https://example.com/b.json").should be_false
  end

  it "raises for an unresolvable reference until it is added" do
    registry = JSON::Schema::Registry.new.add(%({"$ref": "urn:b"}), "urn:a")
    2.times do
      expect_raises(JSON::Schema::InvalidSchemaError, "Unknown schema urn:b") { registry.validator("urn:a") }
    end

    registry.add(%({"type": "string"}), "urn:b")
    registry.validator("urn:a").valid?(json("1")).should be_false
  end
end

describe "format assertion" do
  it "ignores format by default" do
    JSON::Schema::Validator.new(JSON.parse(%({"format": "date"}))).valid?(JSON::Any.new("nope")).should be_true
  end

  it "asserts known formats when enabled" do
    check = ->(format : String, value : String) do
      JSON::Schema::Validator.new(JSON.parse(%({"format": #{format.to_json}})), assert_formats: true).valid?(JSON::Any.new(value))
    end
    check.call("date-time", "2026-02-28T10:00:00Z").should be_true
    check.call("date-time", "2026-02-30T10:00:00Z").should be_false
    check.call("time", "23:59:60.5+01:00").should be_true
    check.call("email", "a@b.c").should be_true
    check.call("email", "a b@c").should be_false
    check.call("uri", "https://x.y/z?q=1").should be_true
    check.call("uri", "not a uri").should be_false
    check.call("uuid", "123e4567-e89b-12d3-a456-426614174000").should be_true
    check.call("ipv4", "256.1.1.1").should be_false
    check.call("ipv6", "::ffff:10.0.0.1").should be_true
    check.call("ipv6", "1::2::3").should be_false
    check.call("hostname", "a-b.example").should be_true
    check.call("regex", "(").should be_false
    check.call("unknown-format", "x").should be_true
  end
end
