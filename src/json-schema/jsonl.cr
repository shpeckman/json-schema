module JSON::Schema
  # Raised when a record written as JSON Lines does not match the schema.
  class InvalidLineError < Exception
    # Returns the rejected record, numbered from the first record of the call.
    getter line : Line(JSON::Any)

    def initialize(@line)
      super(@line.to_s)
    end
  end

  # Holds the outcome of reading one line of a JSON Lines document as a *T*.
  struct Line(T)
    # Returns the 1-based line number in the source, counting blank lines.
    getter number : Int64

    # Returns the record, or `nil` if the line could not be read as a *T*.
    #
    # For a `JSON::Any` record it is `nil` only if the line is not valid JSON; a
    # JSON `null` is a `JSON::Any` holding `nil`.
    getter value : T?

    # Returns the errors, empty if the line is valid.
    #
    # A line that is not valid JSON has a single error with the keyword
    # `"parse"`. A line that matches the schema but cannot be deserialized has a
    # single error with the keyword `"deserialize"`. Both have an empty
    # `Error#schema_location`.
    getter errors : Array(Error)

    def initialize(@number, @value, @errors = [] of Error)
    end

    def valid? : Bool
      @errors.empty?
    end

    # Appends one `line N: /path: message` row per error, or `line N: valid`.
    def to_s(io : IO) : Nil
      return io << "line " << @number << ": valid" if valid?

      @errors.join(io, '\n') do |error, out_io|
        out_io << "line " << @number << ": " << error
      end
    end
  end

  # Writes the schema of each of *types* to *io*, one `.document` per line.
  #
  # ```
  # JSON::Schema.to_jsonl(STDOUT, String, Array(Int32))
  # # {"type":"string"}
  # # {"type":"array","items":{"type":"integer","format":"Int32"}}
  # ```
  def self.to_jsonl(io : IO, *types : *T) : Nil forall T
    {% for type in T %}
      document({{ type.instance }}).to_json(io)
      io << '\n'
    {% end %}
  end

  # Writes each of *records* to *io* as one line of JSON.
  #
  # With a *validator*, every record is checked before it is written. Raises
  # `InvalidLineError` at the first record that does not match; the records
  # before it are already written.
  #
  # ```
  # JSON::Schema.write_jsonl(io, people)
  # JSON::Schema.write_jsonl(io, people, JSON::Schema::Validator.new(Person))
  # ```
  def self.write_jsonl(io : IO, records : Enumerable, validator : Validator? = nil) : Nil
    buffer = IO::Memory.new
    number = 0_i64
    records.each do |record|
      number += 1
      buffer.clear
      record.to_json(buffer)
      # A raw line break can only be whitespace between tokens (raw JSON from a
      # converter), so a space keeps the record on one line.
      bytes = buffer.to_slice
      bytes.map! { |byte| byte === '\n' || byte === '\r' ? 0x20_u8 : byte }

      if validator
        value = JSON.parse(String.new(bytes))
        errors = validator.validate(value)
        raise InvalidLineError.new(Line(JSON::Any).new(number, value, errors)) unless errors.empty?
      end

      buffer << '\n'
      io.write(buffer.to_slice)
    end
  end

  class Validator
    # Yields the outcome of every line of the JSON Lines document *source*,
    # valid or not.
    #
    # Lines are read and validated one at a time. A line that is not valid JSON
    # is yielded as a failed `Line` and does not stop the iteration. Blank lines
    # are skipped. A `String` is the document itself, not a path.
    #
    # ```
    # validator = JSON::Schema::Validator.new(JSON.parse(%({"type": "integer"})))
    # File.open("numbers.jsonl") do |file|
    #   validator.each_jsonl(file) do |line|
    #     line.valid? ? puts(line.value) : STDERR.puts(line)
    #   end
    # end
    # ```
    def each_jsonl(source : IO | String, & : Line(JSON::Any) ->) : Nil
      each_record(source) do |text, number|
        yield check_record(text, number)
      end
    end

    # Yields the outcome of every line of the JSON Lines document *source*, with
    # the lines that match the schema deserialized as *type*.
    #
    # A line that fails, in the schema or in deserialization, is yielded with a
    # `nil` value and does not stop the iteration. Blank lines are skipped. A
    # `String` is the document itself, not a path.
    #
    # ```
    # validator = JSON::Schema::Validator.new(Person)
    # validator.each_jsonl(file, as: Person) do |line|
    #   if person = line.value
    #     puts person.name
    #   else
    #     STDERR.puts line
    #   end
    # end
    # ```
    def each_jsonl(source : IO | String, as type : T.class, & : Line(T) ->) : Nil forall T
      each_record(source) do |text, number|
        line = check_record(text, number)
        yield line.valid? ? read_record(text, number, type) : Line(T).new(number, nil, line.errors)
      end
    end

    # Returns the lines of the JSON Lines document *source* that are not valid
    # JSON or do not match the schema.
    #
    # Blank lines are skipped. A `String` is the document itself, not a path.
    def validate_jsonl(source : IO | String) : Array(Line(JSON::Any))
      failed = [] of Line(JSON::Any)
      each_jsonl(source) { |line| failed << line unless line.valid? }
      failed
    end

    # Returns `true` if every line of the JSON Lines document *source* is valid
    # JSON and matches the schema.
    #
    # Reading stops at the first failing line. Blank lines are skipped. A
    # `String` is the document itself, not a path.
    def valid_jsonl?(source : IO | String) : Bool
      each_record(source) do |text, _|
        value = begin
          JSON.parse(text)
        rescue JSON::ParseException
          return false
        end
        return false unless valid?(value)
      end
      true
    end

    private def each_record(source : IO | String, & : String, Int64 ->) : Nil
      number = 0_i64
      io = source.is_a?(String) ? IO::Memory.new(source) : source
      io.each_line do |text|
        number += 1
        yield text, number unless text.blank?
      end
    end

    private def check_record(text : String, number : Int64) : Line(JSON::Any)
      value = begin
        JSON.parse(text)
      rescue ex : JSON::ParseException
        return Line(JSON::Any).new(number, nil, [parse_error(ex)])
      end
      Line(JSON::Any).new(number, value, validate(value))
    end

    # Rescues everything: converters and `after_initialize` may raise any type.
    private def read_record(text : String, number : Int64, type : T.class) : Line(T) forall T
      Line(T).new(number, T.from_json(text))
    rescue ex
      # Positions are relative to the single line, see `#parse_error`.
      reason = ex.message.to_s.gsub(/ at line \d+, column \d+/, "").gsub(/\n\s*/, ", ")
      Line(T).new(number, nil, [Error.new("", "", "deserialize", "Can't deserialize as #{T}: #{reason}")])
    end

    # The exception message ends in a position relative to the single line, so
    # its "line 1" would contradict `Line#number`.
    private def parse_error(ex : JSON::ParseException) : Error
      reason = ex.message.to_s.rchop(" at line #{ex.line_number}, column #{ex.column_number}")
      Error.new("", "", "parse", "Invalid JSON at column #{ex.column_number}: #{reason}")
    end
  end
end
