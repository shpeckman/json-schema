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
      lines = [] of JSON::Schema::Line
      validator.each_jsonl(%({"id": 1}\n{"id": "x"}\n{"id": 3}\n)) { |line| lines << line }

      lines.map(&.number).should eq [1, 2, 3]
      lines.map(&.valid?).should eq [true, false, true]
      lines[0].value.should eq JSON.parse(%({"id": 1}))
      lines[1].value.should eq JSON.parse(%({"id": "x"}))
      lines[1].errors.map(&.instance_location).should eq ["/id"]
      lines[1].errors.map(&.keyword).should eq ["type"]
    end

    it "keeps going after a line that is not valid JSON" do
      lines = [] of JSON::Schema::Line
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
      lines = [] of JSON::Schema::Line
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
