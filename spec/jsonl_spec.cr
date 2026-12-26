require "./spec_helper"

private def validator : JSON::Schema::Validator
  JSON::Schema::Validator.new(JSON.parse(%({
    "type": "object",
    "required": ["id"],
    "properties": {"id": {"type": "integer"}, "name": {"type": "string"}}
  })))
end

private def validator(schema : String) : JSON::Schema::Validator
  JSON::Schema::Validator.new(JSON.parse(schema))
end

enum JSONLColor
  Red
  DarkBlue
end

struct JSONLPerson
  include JSON::Serializable

  getter name : String
  getter age : Int32?
  getter color : JSONLColor?
  getter born : Time?
  getter friends : Array(JSONLPerson)?

  def initialize(@name, @age = nil, @color = nil, @born = nil, @friends = nil)
  end
end

struct JSONLRaw
  include JSON::Serializable

  @[JSON::Field(converter: String::RawConverter)]
  getter raw : String

  def initialize(@raw)
  end
end

# Fails the spec if anything is read after the first two lines.
private class TwoLineIO < IO
  def initialize
    @data = IO::Memory.new(%({"id": 1}\n{"id": "x"}\n))
  end

  def read(slice : Bytes) : Int32
    count = @data.read(slice)
    raise "read past the failing line" if count.zero?
    count
  end

  def write(slice : Bytes) : Nil
    raise IO::Error.new("read-only")
  end
end

describe "JSON Lines validation" do
  describe "#each_jsonl" do
    it "yields every line with its value and errors" do
      lines = [] of JSON::Schema::Line(JSON::Any)
      validator.each_jsonl(%({"id": 1}\n{"id": "x"}\n{"id": 3}\n)) { |line| lines << line }

      lines.map(&.number).should eq [1, 2, 3]
      lines.map(&.valid?).should eq [true, false, true]
      lines[0].value.should eq JSON.parse(%({"id": 1}))
      lines[1].value.should eq JSON.parse(%({"id": "x"}))
      lines[1].errors.map(&.instance_location).should eq ["/id"]
      lines[1].errors.map(&.keyword).should eq ["type"]
    end

    it "keeps going after a line that is not valid JSON" do
      lines = [] of JSON::Schema::Line(JSON::Any)
      validator.each_jsonl(%({"id": 1}\n{"id":\n{"id": "x"}\n{"id": 4})) { |line| lines << line }

      lines.map(&.valid?).should eq [true, false, false, true]
      lines[1].value.should be_nil
      lines[1].errors.size.should eq 1
      error = lines[1].errors.first
      error.keyword.should eq "parse"
      error.instance_location.should eq ""
      error.schema_location.should eq ""
      error.message.should start_with "Invalid JSON at column 7: "
      lines[2].errors.first.keyword.should eq "type"
    end

    it "accepts scalar and null records" do
      lines = [] of JSON::Schema::Line(JSON::Any)
      validator(%({"type": ["integer", "null"]})).each_jsonl("1\nnull\n\"a\"\n") { |line| lines << line }

      lines.map(&.valid?).should eq [true, true, false]
      lines[1].value.should eq JSON::Any.new(nil)
      lines[1].value.should_not be_nil
    end

    it "reads one line at a time from an IO" do
      numbers = [] of Int64
      expect_raises(Exception, "read past the failing line") do
        validator.each_jsonl(TwoLineIO.new) { |line| numbers << line.number }
      end
      numbers.should eq [1, 2]
    end
  end

  describe "#validate_jsonl" do
    it "returns only the failing lines" do
      failed = validator.validate_jsonl(%({"id": 1}\n{}\n{"id": 3}\n[]\n))
      failed.map(&.number).should eq [2, 4]
    end

    it "accepts an IO" do
      failed = validator.validate_jsonl(IO::Memory.new(%({"id": 1}\n{})))
      failed.map(&.number).should eq [2]
    end

    it "skips blank lines but counts them" do
      failed = validator.validate_jsonl(%(\n{"id": 1}\n\n  \t\n{}\n\n))
      failed.map(&.number).should eq [5]
    end

    it "handles CRLF line endings" do
      failed = validator.validate_jsonl(%({"id": 1}\r\n\r\n{}\r\n{"id": 4}\r\n))
      failed.map(&.number).should eq [3]
    end

    it "rejects several values on one line and values spanning lines" do
      validator("true").validate_jsonl("1 2\n[1,\n2]\n").map(&.number).should eq [1, 2, 3]
    end

    it "returns nothing for an empty document" do
      validator.validate_jsonl("").should be_empty
      validator.validate_jsonl("\n\n").should be_empty
    end
  end

  describe "#valid_jsonl?" do
    it "returns whether every line is valid" do
      validator.valid_jsonl?(%({"id": 1}\n\n{"id": 2})).should be_true
      validator.valid_jsonl?(%({"id": 1}\n{})).should be_false
      validator.valid_jsonl?(IO::Memory.new(%({"id": 1}\n))).should be_true
      validator.valid_jsonl?("").should be_true
    end

    it "returns false for a line that is not valid JSON" do
      validator.valid_jsonl?(%({"id": 1}\n{"id":\n)).should be_false
    end

    it "stops at the first failing line" do
      validator.valid_jsonl?(TwoLineIO.new).should be_false
    end
  end

  describe JSON::Schema::Line do
    it "formats every error with the line number" do
      failed = validator.validate_jsonl(%({"id": 1}\n{"id": "x", "name": 1}\n{"id":\n))
      rows = failed[0].to_s.lines
      rows.size.should eq 2
      rows[0].should start_with "line 2: /id: "
      rows[1].should start_with "line 2: /name: "

      failed[1].to_s.should start_with "line 3: /: Invalid JSON at column 7: "
      failed[1].to_s.should_not contain "line 1"
    end

    it "formats a valid line" do
      validator.each_jsonl(%({"id": 1})) { |line| line.to_s.should eq "line 1: valid" }
    end
  end
end

describe "JSON Lines from types" do
  describe "JSON::Schema.document" do
    it "collects nested and self referencing types under $defs" do
      document = JSON::Schema.document(JSONLPerson)
      document["$ref"].should eq "#/$defs/JSONLPerson"
      document["$defs"].as_h.keys.sort!.should eq ["JSONLColor", "JSONLPerson"]
    end

    it "leaves $defs out when nothing is referenced" do
      JSON::Schema.document(Int32 | String).as_h.keys.should eq ["anyOf"]
    end
  end

  describe "Validator.new(type)" do
    it "validates against the type's schema" do
      people = JSON::Schema::Validator.new(JSONLPerson)
      people.valid_jsonl?(%({"name": "a", "friends": [{"name": "b", "color": "dark_blue"}]})).should be_true
      people.validate_jsonl(%({"name": "a", "friends": [{}]})).first.errors.map(&.instance_location).should eq ["/friends", "/friends/0"]
    end

    it "accepts unions and generic types" do
      JSON::Schema::Validator.new(Int32 | String).validate_jsonl("1\n\"a\"\ntrue").map(&.number).should eq [3]
      JSON::Schema::Validator.new(Hash(String, JSONLPerson)).valid_jsonl?(%({"x": {"name": "a"}})).should be_true
    end

    it "passes assert_formats on" do
      source = %({"name": "a", "born": "nope"})
      JSON::Schema::Validator.new(JSONLPerson).valid_jsonl?(source).should be_true
      JSON::Schema::Validator.new(JSONLPerson, assert_formats: true).valid_jsonl?(source).should be_false
    end
  end

  describe "#each_jsonl with a type" do
    it "deserializes valid lines and reports the others" do
      source = %({"name": "a"}\n{"name": 1}\n\n{"name":\n{"name": "b", "age": 3})
      lines = [] of JSON::Schema::Line(JSONLPerson)
      JSON::Schema::Validator.new(JSONLPerson).each_jsonl(source, as: JSONLPerson) { |line| lines << line }

      lines.map(&.number).should eq [1, 2, 4, 5]
      lines.map(&.value.try(&.name)).should eq ["a", nil, nil, "b"]
      lines.map(&.errors.map(&.keyword)).should eq [[] of String, ["type"], ["parse"], [] of String]
    end

    it "reports values that match the schema but do not deserialize" do
      source = %({"name": "a", "age": 99999999999}\n{"name": "b", "born": "nope"}\n{"name": "c"})
      lines = [] of JSON::Schema::Line(JSONLPerson)
      JSON::Schema::Validator.new(JSONLPerson).each_jsonl(IO::Memory.new(source), as: JSONLPerson) { |line| lines << line }

      lines.map(&.errors.map(&.keyword)).should eq [["deserialize"], ["deserialize"], [] of String]
      lines[0].to_s.should eq "line 1: /: Can't deserialize as JSONLPerson: Couldn't parse (Int32 | Nil) from 99999999999, parsing JSONLPerson#age"
      lines[2].value.try(&.name).should eq "c"
    end

    it "reads union records" do
      values = [] of Int32 | String | Nil
      JSON::Schema::Validator.new(Int32 | String).each_jsonl("1\n\"a\"", as: Int32 | String) { |line| values << line.value }
      values.should eq [1, "a"]
    end
  end

  describe "JSON::Schema.to_jsonl" do
    it "writes one standalone schema per type" do
      io = IO::Memory.new
      JSON::Schema.to_jsonl(io, JSONLPerson, Array(Int32), Int32 | String)
      lines = io.to_s.lines
      lines.map { |line| JSON.parse(line) }.should eq [
        JSON::Schema.document(JSONLPerson), JSON::Schema.document(Array(Int32)), JSON::Schema.document(Int32 | String),
      ]
      io.to_s.should end_with "}\n"
    end
  end

  describe "JSON::Schema.write_jsonl" do
    it "writes records that read back" do
      people = [JSONLPerson.new("a\nb", 1, JSONLColor::DarkBlue, Time.utc(2020, 1, 2)), JSONLPerson.new("c", friends: [JSONLPerson.new("d")])]
      validator = JSON::Schema::Validator.new(JSONLPerson, assert_formats: true)
      io = IO::Memory.new
      JSON::Schema.write_jsonl(io, people, validator)
      io.to_s.lines.size.should eq 2

      read = [] of JSONLPerson?
      validator.each_jsonl(io.rewind, as: JSONLPerson) { |line| read << line.value }
      read.should eq people
    end

    it "keeps raw multi-line JSON on one line" do
      io = IO::Memory.new
      JSON::Schema.write_jsonl(io, [JSONLRaw.new("[1,\r\n2]")])
      io.to_s.should eq %({"raw":[1,  2]}\n)
    end

    it "raises before writing a record that does not match" do
      io = IO::Memory.new
      error = expect_raises(JSON::Schema::InvalidLineError, "line 2: /: ") do
        JSON::Schema.write_jsonl(io, [1, "a", 3], JSON::Schema::Validator.new(Int32))
      end
      error.line.number.should eq 2
      error.line.value.should eq "a"
      io.to_s.should eq "1\n"
    end

    it "writes unchecked without a validator" do
      io = IO::Memory.new
      JSON::Schema.write_jsonl(io, {1, "a", nil}.each)
      io.to_s.should eq %(1\n"a"\nnull\n)
    end
  end
end
