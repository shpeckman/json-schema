require "./spec_helper"

private def validator(schema : String, **options) : JSON::Schema::Validator
  JSON::Schema::Validator.new(JSON.parse(schema), **options)
end

private def nested(depth : Int32) : JSON::Any
  (1..depth).reduce(JSON::Any.new(1_i64)) { |value, _| JSON::Any.new([value]) }
end

describe "untrusted schemas" do
  {
    "a schema that is its own reference" => %({"$ref": "#"}),
    "references in a circle"             => %({"$ref": "#/$defs/a", "$defs": {"a": {"$ref": "#/$defs/b"}, "b": {"$ref": "#/$defs/a"}}}),
    "a cycle below properties"           => %({"properties": {"x": {"$ref": "#/$defs/a"}}, "$defs": {"a": {"allOf": [{"$ref": "#/$defs/a"}]}}}),
    "a cycle through anyOf"              => %({"anyOf": [{"type": "string"}, {"$ref": "#"}]}),
    "a cycle through not"                => %({"not": {"$ref": "#"}}),
    "a cycle through then"               => %({"if": true, "then": {"$ref": "#"}}),
    "a cycle through dependentSchemas"   => %({"dependentSchemas": {"a": {"$ref": "#"}}}),
  }.each do |name, schema|
    it "rejects #{name}" do
      expect_raises(JSON::Schema::InvalidSchemaError, "endlessly") { validator(schema) }
    end
  end

  it "accepts recursion into a part of the value" do
    v = validator(%({"type": "object", "properties": {"child": {"$ref": "#"}, "all": {"items": {"anyOf": [{"$ref": "#"}]}}}}))
    v.valid?(JSON.parse(%({"child": {"child": {}}, "all": [{}]}))).should be_true
    v.valid?(JSON.parse(%({"child": {"child": 1}}))).should be_false
  end

  it "accepts a definition used twice for the same value" do
    v = validator(%({"allOf": [{"$ref": "#/$defs/a"}, {"$ref": "#/$defs/a"}], "$defs": {"a": {"type": "string"}}}))
    v.valid?(JSON::Any.new("x")).should be_true
  end

  it "rejects a cycle on every call and keeps the registry usable" do
    registry = JSON::Schema::Registry.new
    registry.add(%({"$ref": "#"}), "urn:bad").add(%({"type": "string"}), "urn:good")
    2.times { expect_raises(JSON::Schema::InvalidSchemaError, "endlessly") { registry.validator("urn:bad") } }
    registry.validator("urn:good").valid?(JSON::Any.new("x")).should be_true
  end

  [
    %({"type": 5}), %({"type": [5]}), %({"type": null}), %({"properties": null}), %({"properties": {"a": null}}),
    %({"patternProperties": []}), %({"required": [1]}), %({"required": "a"}), %({"dependentRequired": {"a": 1}}),
    %({"dependentRequired": {"a": [1]}}), %({"dependentSchemas": 1}), %({"pattern": 1}), %({"$ref": 1}),
    %({"enum": 1}), %({"items": 1}), %({"$ref": "http://a:b/"}),
    %({"properties": {"a": {"$id": "//a:b/"}}}),
  ].each do |schema|
    it "raises InvalidSchemaError for #{schema}" do
      expect_raises(JSON::Schema::InvalidSchemaError) { validator(schema) }
    end
  end

  it "accepts sizes beyond Int32" do
    validator(%({"maxLength": 9007199254740991})).valid?(JSON::Any.new("x")).should be_true
    validator(%({"minItems": 9007199254740991})).valid?(JSON.parse("[1]")).should be_false
  end

  it "raises LimitError for patterns that backtrack too much" do
    subject = "a" * 40 + "!"
    expect_raises(JSON::Schema::LimitError) { validator(%({"pattern": "^(a+)+$"})).valid?(JSON::Any.new(subject)) }
    expect_raises(JSON::Schema::LimitError) { validator(%({"not": {"pattern": "^(a+)+$"}})).valid?(JSON::Any.new(subject)) }
    expect_raises(JSON::Schema::LimitError) do
      validator(%({"patternProperties": {"^(a+)+$": true}})).validate(JSON::Any.new({subject => JSON::Any.new(1_i64)}))
    end
  end

  it "ignores patterns without check_patterns" do
    schema = %q({"pattern": "^\\u0041$", "patternProperties": {"^x": {"type": "string"}}})
    expect_raises(JSON::Schema::InvalidSchemaError) { validator(schema) }
    v = validator(schema, check_patterns: false)
    v.valid?(JSON::Any.new("b")).should be_true
    v.valid?(JSON.parse(%({"x": 1}))).should be_false

    registry = JSON::Schema::Registry.new(JSON::Schema::Registry.new(check_patterns: false))
    registry.check_patterns?.should be_false
  end

  it "raises for reference chains that are too long instead of overflowing the stack" do
    defs = (0...50_000).map { |i| %("d#{i}": {"allOf": [{"$ref": "#/$defs/d#{i + 1}"}]}) }
    schema = %({"$ref": "#/$defs/d0", "$defs": {#{defs.join(",")}, "d50000": {}}})
    expect_raises(JSON::Schema::InvalidSchemaError, "too deeply") { validator(schema) }
  end

  it "checks up to its nesting limit without overflowing the stack of a fiber" do
    v = validator(%({"allOf": [{"anyOf": [{"items": {"$ref": "#"}}]}]}))
    done = Channel(Bool | Exception).new
    spawn { done.send(begin
      v.valid?(nested(900))
    rescue ex
      ex
    end) }
    done.receive.should be_true
    spawn { done.send(begin
      v.valid?(nested(100_000))
    rescue ex
      ex
    end) }
    done.receive.should be_a(JSON::Schema::LimitError)
  end

  it "compiles schemas as deep as its limit in a fiber" do
    defs = (0...600).map { |i| %("d#{i}": {"items": {"properties": {"a": {"$ref": "#/$defs/d#{i + 1}"}}}}) }
    schema = %({"$ref": "#/$defs/d0", "$defs": {#{defs.join(",")}, "d600": {}}})
    done = Channel(Bool | Exception).new
    spawn { done.send(begin
      validator(schema).valid?(JSON.parse("[]"))
    rescue ex
      ex
    end) }
    done.receive.should be_true
  end
end
