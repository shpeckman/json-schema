module JSON::Schema
  # Holds the outcome of validating one line of a JSON Lines document.
  struct Line
    # Returns the 1-based line number in the source, counting blank lines.
    getter number : Int64

    # Returns the parsed value, or `nil` if the line is not valid JSON.
    #
    # A JSON `null` is a `JSON::Any` holding `nil`, not `nil` itself.
    getter value : JSON::Any?

    # Returns the validation errors, empty if the line is valid.
    #
    # A line that is not valid JSON has a single error with the keyword
    # `"parse"` and an empty `Error#schema_location`.
    getter errors : Array(Error)

    def initialize(@number, @value, @errors)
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
    def each_jsonl(source : IO, & : Line ->) : Nil
      each_record(source) do |text, number|
        yield check_record(text, number)
      end
    end

    # :ditto:
    def each_jsonl(source : String, & : Line ->) : Nil
      each_jsonl(IO::Memory.new(source)) { |line| yield line }
    end

    # Returns the lines of the JSON Lines document *source* that are not valid
    # JSON or do not match the schema.
    #
    # Blank lines are skipped. A `String` is the document itself, not a path.
    def validate_jsonl(source : IO | String) : Array(Line)
      failed = [] of Line
      each_jsonl(source) { |line| failed << line unless line.valid? }
      failed
    end

    # Returns `true` if every line of the JSON Lines document *source* is valid
    # JSON and matches the schema.
    #
    # Reading stops at the first failing line. Blank lines are skipped. A
    # `String` is the document itself, not a path.
    def valid_jsonl?(source : IO) : Bool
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

    # :ditto:
    def valid_jsonl?(source : String) : Bool
      valid_jsonl?(IO::Memory.new(source))
    end

    private def each_record(source : IO, & : String, Int64 ->) : Nil
      number = 0_i64
      source.each_line do |text|
        number += 1
        yield text, number unless text.blank?
      end
    end

    private def check_record(text : String, number : Int64) : Line
      value = begin
        JSON.parse(text)
      rescue ex : JSON::ParseException
        return Line.new(number, nil, [parse_error(ex)])
      end
      Line.new(number, value, validate(value))
    end

    # The exception message ends in a position relative to the single line, so
    # its "line 1" would contradict `Line#number`.
    private def parse_error(ex : JSON::ParseException) : Error
      reason = ex.message.to_s.rchop(" at line #{ex.line_number}, column #{ex.column_number}")
      Error.new("", "", "parse", "Invalid JSON at column #{ex.column_number}: #{reason}")
    end
  end
end
