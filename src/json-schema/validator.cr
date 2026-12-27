require "json"
require "uri"

module JSON::Schema
  # Raised when a schema is malformed or references a schema the registry does not hold.
  class InvalidSchemaError < Exception
  end

  # Raised when a value cannot be checked within the limits on pattern matching and nesting.
  #
  # The value is neither valid nor invalid. Only schemas or values built to exhaust the
  # validator get here, so treat it as a rejection when either is untrusted.
  class LimitError < Exception
  end

  # A single failure reported by `Validator#validate`.
  struct Error
    # JSON Pointer to the failing value inside the validated instance; empty for the root.
    getter instance_location : String
    # Absolute URI of the failing schema keyword.
    getter schema_location : String
    # Name of the failing keyword, such as `"required"` or `"type"`.
    getter keyword : String
    getter message : String

    def initialize(@instance_location : String, @schema_location : String, @keyword : String, @message : String)
    end

    def to_s(io : IO) : Nil
      io << (@instance_location.empty? ? "/" : @instance_location) << ": " << @message
    end
  end

  # Holds schema documents by URI and compiles validators from them.
  #
  # Every `$ref` resolves against the documents in the registry; nothing is fetched.
  #
  # ```
  # registry = JSON::Schema::Registry.new
  # registry.add(JSON.parse(%({"$id": "https://example.com/a.json", "type": "string"})))
  # registry.validator("https://example.com/a.json").valid?(JSON::Any.new("x")) # => true
  # ```
  class Registry
    @resources = {} of String => {String, JSON::Any}
    @nodes = {} of String => Node
    @unverified = [] of Node
    @depth = 0

    # Compiling one level takes under 2 KiB of stack, of the 8 MiB a fiber has.
    private MAX_DEPTH = 2000

    # Returns `true` when `format` is asserted rather than treated as an annotation.
    getter? assert_formats : Bool

    # Returns `true` when `pattern` is checked rather than treated as an annotation.
    getter? check_patterns : Bool

    # Creates an empty registry; *assert_formats* makes `format` fail on malformed values.
    #
    # Asserted formats: `date-time`, `date`, `time`, `email`, `uri`, `uri-reference`, `uuid`,
    # `ipv4`, `ipv6`, `hostname`, `regex`. Other formats are ignored.
    #
    # Without *check_patterns*, `pattern` is ignored, which accepts schemas whose patterns
    # PCRE2 cannot compile. `patternProperties` always applies.
    def initialize(@assert_formats : Bool = false, @check_patterns : Bool = true)
    end

    # Returns a registry holding the same documents as *other*.
    def initialize(other : Registry, @assert_formats : Bool = other.assert_formats?, @check_patterns : Bool = other.check_patterns?)
      @resources = other.@resources.dup
    end

    # Adds the schema document *schema* under *uri*, or under its `$id` when *uri* is `nil`.
    #
    # Raises `InvalidSchemaError` when neither is given, or when an `$id` is not a valid URI.
    def add(schema : JSON::Any, uri : String? = nil) : self
      base = uri || schema.as_h?.try(&.["$id"]?.try(&.as_s?)) ||
             raise InvalidSchemaError.new("Schema has no $id and no uri was given")
      base = Schema.strip_fragment(base)
      @resources[base] = {base, schema}
      index(schema, base, "", top: true)
      @nodes.clear
      self
    end

    # :ditto:
    def add(schema : String, uri : String? = nil) : self
      add(JSON.parse(schema), uri)
    end

    # Returns `true` when a document is registered under *uri*.
    def includes?(uri : String) : Bool
      @resources.has_key?(Schema.strip_fragment(uri))
    end

    # Returns a validator for the schema at *uri*, which may carry a JSON Pointer or `$anchor` fragment.
    #
    # Raises `InvalidSchemaError` when the schema, or any schema it references, is missing or
    # malformed, or applies itself to the same value without end, as `{"$ref": "#"}` does.
    def validator(uri : String) : Validator
      node = resolve(uri)
      reject_cycles
      Validator.new(node)
    rescue ex
      # Drops the half-built nodes, which would otherwise be returned by the next call.
      @nodes.clear
      @unverified.clear
      @depth = 0
      raise ex
    end

    # Raises if a new node reaches itself through keywords that check the same value.
    #
    # Older nodes were compiled along with everything they reach, so they cannot be part of
    # a new cycle. The walk keeps its own stack: a path can be longer than compilation was deep.
    private def reject_cycles : Nil
      active = Set(Node).new.compare_by_identity
      done = Set(Node).new.compare_by_identity
      stack = [] of {Node, Bool}
      @unverified.each do |start|
        stack << {start, false}
        while entry = stack.pop?
          node, leaving = entry
          if leaving
            active.delete(node)
            done << node
          elsif active.includes?(node)
            raise InvalidSchemaError.new("Schema at #{node.location} applies itself to the same value endlessly")
          elsif !done.includes?(node)
            active << node
            stack << {node, true}
            node.each_in_place { |child| stack << {child, false} }
          end
        end
      end
      @unverified.clear
    end

    protected def resolve(uri : String) : Node
      doc, _, fragment = uri.partition('#')
      if fragment.empty? || fragment.starts_with?('/')
        base, root = @resources[doc]? || raise InvalidSchemaError.new("Unknown schema #{doc}")
        compile(Schema.pointer(root, fragment, uri), base, "#{doc}##{fragment}")
      else
        base, schema = @resources[uri]? || raise InvalidSchemaError.new("Unknown anchor #{uri}")
        compile(schema, base, uri)
      end
    end

    protected def compile(schema : JSON::Any, base : String, location : String) : Node
      @nodes[location]? || begin
        raise InvalidSchemaError.new("Schema at #{location} is nested too deeply") if @depth >= MAX_DEPTH
        node = Node.new(location)
        @nodes[location] = node
        @unverified << node
        @depth += 1
        node.build(self, schema, base)
        @depth -= 1
        node
      end
    end

    private SCHEMA_MAPS   = {"$defs", "definitions", "properties", "patternProperties", "dependentSchemas"}
    private SCHEMA_LISTS  = {"allOf", "anyOf", "oneOf", "prefixItems", "items"}
    private SCHEMA_SINGLE = {"items", "additionalProperties", "unevaluatedProperties", "unevaluatedItems",
                             "contains", "propertyNames", "not", "if", "then", "else"}

    # Records embedded `$id` resources and `$anchor`s.
    private def index(schema : JSON::Any, base : String, pointer : String, top = false) : Nil
      h = schema.as_h? || return
      if !top && (id = h["$id"]?.try(&.as_s?))
        base = Schema.strip_fragment(Schema.resolve_uri(base, id))
        @resources[base] = {base, schema}
      end
      if anchor = h["$anchor"]?.try(&.as_s?)
        @resources["#{base}##{anchor}"] = {base, schema}
      end
      h.each do |key, value|
        if SCHEMA_MAPS.includes?(key)
          value.as_h?.try &.each { |name, sub| index(sub, base, "#{pointer}/#{key}/#{Schema.escape(name)}") }
        elsif SCHEMA_LISTS.includes?(key) && (list = value.as_a?)
          list.each_with_index { |sub, i| index(sub, base, "#{pointer}/#{key}/#{i}") }
        elsif SCHEMA_SINGLE.includes?(key)
          index(value, base, "#{pointer}/#{key}")
        end
      end
    end
  end

  # Checks JSON values against a compiled schema.
  class Validator
    protected def initialize(@node : Node)
    end

    # Returns a validator for the standalone schema *schema*.
    #
    # See `Registry.new` for *assert_formats* and *check_patterns*.
    #
    # Raises `InvalidSchemaError` when *schema* is malformed or references other documents.
    def self.new(schema : JSON::Any, assert_formats : Bool = false, check_patterns : Bool = true) : Validator
      uri = schema.as_h?.try(&.["$id"]?.try(&.as_s?)) || "urn:json-schema:root"
      Registry.new(assert_formats, check_patterns).add(schema, uri).validator(uri)
    end

    # Returns a validator for the schema generated from *type*, see `JSON::Schema.document`.
    #
    # ```
    # JSON::Schema::Validator.new(Array(Int32)).valid?(JSON.parse("[1, 2]")) # => true
    # ```
    def self.new(type : T.class, assert_formats : Bool = false, check_patterns : Bool = true) : Validator forall T
      new(JSON::Schema.document(type), assert_formats, check_patterns)
    end

    # Returns every failure of *value*; empty when *value* is valid.
    #
    # Raises `LimitError` when a pattern or the nesting exceeds what can be checked.
    def validate(value : JSON::Any) : Array(Error)
      errors = [] of Error
      @node.check(value, Path.new, errors, nil)
      errors
    end

    # Returns `true` when *value* is valid.
    #
    # Raises `LimitError` when a pattern or the nesting exceeds what can be checked.
    def valid?(value : JSON::Any) : Bool
      @node.check(value, Path.new, nil, nil)
    end
  end

  protected def self.strip_fragment(uri : String) : String
    uri.partition('#')[0]
  end

  protected def self.resolve_uri(base : String, ref : String) : String
    return "#{strip_fragment(base)}#{ref}" if ref.starts_with?('#')
    return ref if ref.matches?(/\A[A-Za-z][A-Za-z0-9+.\-]*:/)
    URI.parse(base).resolve(ref).to_s
  rescue ex : URI::Error
    raise InvalidSchemaError.new("Invalid reference #{ref.inspect} in #{base}: #{ex.message}")
  end

  # Matches *string*, turning an exhausted PCRE2 limit into a `LimitError`.
  protected def self.matches?(regex : Regex, string : String) : Bool
    regex.matches?(string)
  rescue ex : Regex::Error
    raise LimitError.new("Pattern #{regex.source.inspect} is too expensive to match: #{ex.message}")
  end

  protected def self.escape(token : String) : String
    token.gsub('~', "~0").gsub('/', "~1")
  end

  protected def self.pointer(root : JSON::Any, fragment : String, uri : String) : JSON::Any
    return root if fragment.empty?
    fragment.lchop('/').split('/').reduce(root) do |node, raw|
      token = URI.decode(raw).gsub("~1", "/").gsub("~0", "~")
      found = case inner = node.raw
              when Hash  then inner[token]?
              when Array then token.to_i?.try { |i| inner[i]? }
              end
      found || raise InvalidSchemaError.new("Unresolvable reference #{uri}")
    end
  end

  # Instance location as a stack of reference tokens.
  private class Path
    @tokens = [] of String
    @depth = 0

    # Checking one level takes under 1.5 KiB of stack, of the 8 MiB a fiber has.
    private MAX_DEPTH = 4000

    # Counts the nodes being checked, one inside the other.
    def nest(& : -> Bool) : Bool
      raise LimitError.new("Value and schema are nested too deeply at #{self}") if @depth >= MAX_DEPTH
      @depth += 1
      result = yield
      @depth -= 1
      result
    end

    def push(token : String | Int32) : Nil
      @tokens << token.to_s
    end

    def pop : Nil
      @tokens.pop
    end

    def to_s(io : IO) : Nil
      @tokens.each { |token| io << '/' << Schema.escape(token) }
    end
  end

  private class Node
    @keywords = [] of Keyword
    @accept : Bool? = nil
    @unevaluated_properties : Node? = nil
    @unevaluated_items : Node? = nil

    getter location : String

    def initialize(@location : String)
    end

    # Yields the nodes that check the same value as this one.
    def each_in_place(& : Node ->) : Nil
      @keywords.each { |keyword| keyword.in_place.each { |node| yield node } }
    end

    def rejects_all? : Bool
      @accept == false
    end

    def build(registry : Registry, schema : JSON::Any, base : String) : Nil
      case raw = schema.raw
      when Bool
        @accept = raw
      when Hash
        if id = raw["$id"]?.try(&.as_s?)
          base = Schema.resolve_uri(base, id)
        end
        compiler = Compiler.new(registry, raw, base, @location)
        @keywords = compiler.keywords
        @unevaluated_properties = compiler.unevaluated_properties
        @unevaluated_items = compiler.unevaluated_items
      else
        raise InvalidSchemaError.new("Schema at #{@location} must be an object or boolean")
      end
    end

    def check(value : JSON::Any, path : Path, errors : Array(Error)?, seen : Set(String | Int32)?) : Bool
      path.nest { check_keywords(value, path, errors, seen) }
    end

    private def check_keywords(value : JSON::Any, path : Path, errors : Array(Error)?, seen : Set(String | Int32)?) : Bool
      if accept = @accept
        return accept
      elsif accept == false
        errors << Error.new(path.to_s, @location, "false", "Value is not allowed") if errors
        return false
      end

      hash = value.as_h?
      array = value.as_a?
      rule = hash ? @unevaluated_properties : array ? @unevaluated_items : nil
      local = rule ? Set(String | Int32).new : seen
      ok = true
      @keywords.each do |keyword|
        next if keyword.check(value, path, errors, local)
        return false unless errors
        ok = false
      end

      if rule && local
        hash.try &.each do |key, item|
          next if check_unevaluated(rule, "unevaluatedProperties", "Property", key, item, path, errors, local)
          return false unless errors
          ok = false
        end
        array.try &.each_with_index do |item, index|
          next if check_unevaluated(rule, "unevaluatedItems", "Item", index, item, path, errors, local)
          return false unless errors
          ok = false
        end
        seen.concat(local) if seen && ok
      end
      ok
    end

    private def check_unevaluated(rule : Node, keyword : String, label : String, key : String | Int32, item : JSON::Any, path : Path, errors : Array(Error)?, seen : Set(String | Int32)) : Bool
      return true if seen.includes?(key)
      path.push(key)
      good = rule.check(item, path, nil, nil)
      if good
        seen << key
      elsif errors
        errors << Error.new(path.to_s, "#{@location}/#{keyword}", keyword, "#{label} #{key.inspect} is not allowed")
      end
      path.pop
      good
    end
  end

  private class Compiler
    getter keywords = [] of Keyword
    getter unevaluated_properties : Node? = nil
    getter unevaluated_items : Node? = nil

    def initialize(@registry : Registry, @schema : Hash(String, JSON::Any), @base : String, @location : String)
      compile_type
      compile_values
      compile_object
      compile_array
      compile_number
      compile_string
      compile_applicators
    end

    private def sub(key : String, schema : JSON::Any) : Node
      @registry.compile(schema, @base, "#{@location}/#{key}")
    end

    private def loc(key : String) : String
      "#{@location}/#{key}"
    end

    private def number(key : String) : Float64?
      @schema[key]?.try { |v| v.as_f? || v.as_i64?.try(&.to_f) }
    end

    private def count(key : String) : Int64?
      @schema[key]?.try(&.as_i64?)
    end

    private def object(key : String) : Hash(String, JSON::Any)?
      @schema[key]?.try { |v| v.as_h? || raise InvalidSchemaError.new("#{loc(key)} must be an object") }
    end

    private def string(key : String) : String?
      @schema[key]?.try { |v| v.as_s? || raise InvalidSchemaError.new("#{loc(key)} must be a string") }
    end

    private def strings(values : Array(JSON::Any), key : String) : Array(String)
      values.map { |v| v.as_s? || raise InvalidSchemaError.new("#{loc(key)} must only hold strings") }
    end

    private def list(key : String) : Array(JSON::Any)?
      @schema[key]?.try { |v| v.as_a? || raise InvalidSchemaError.new("#{loc(key)} must be an array") }
    end

    private def compile_type : Nil
      return unless type = @schema["type"]?
      names = strings(type.as_a? || [type], "type")
      @keywords << TypeKeyword.new(@location, names)
    end

    private def compile_values : Nil
      if values = list("enum")
        @keywords << EnumKeyword.new(@location, values)
      end
      if @schema.has_key?("const")
        @keywords << ConstKeyword.new(@location, @schema["const"])
      end
    end

    private def compile_object : Nil
      properties = object("properties").try(&.to_h { |k, v| {k, sub("properties/#{Schema.escape(k)}", v)} })
      patterns = object("patternProperties").try(&.map { |k, v| {regex(k), sub("patternProperties/#{Schema.escape(k)}", v)} })
      additional = @schema["additionalProperties"]?.try { |v| sub("additionalProperties", v) }
      if properties || patterns || additional
        @keywords << PropertiesKeyword.new(@location, properties || {} of String => Node, patterns || [] of {Regex, Node}, additional)
      end
      if required = list("required")
        @keywords << RequiredKeyword.new(@location, strings(required, "required"))
      end
      if dependent = object("dependentRequired")
        dependent.each do |key, names|
          list = names.as_a? || raise InvalidSchemaError.new("#{loc("dependentRequired")} must only hold arrays")
          @keywords << DependentRequiredKeyword.new(@location, key, strings(list, "dependentRequired"))
        end
      end
      if dependent = object("dependentSchemas")
        dependent.each do |key, schema|
          @keywords << DependentSchemasKeyword.new(@location, key, sub("dependentSchemas/#{Schema.escape(key)}", schema))
        end
      end
      if names = @schema["propertyNames"]?
        @keywords << PropertyNamesKeyword.new(@location, sub("propertyNames", names))
      end
      min, max = count("minProperties"), count("maxProperties")
      @keywords << SizeKeyword.new(@location, :properties, min, max) if min || max
      @unevaluated_properties = @schema["unevaluatedProperties"]?.try { |v| sub("unevaluatedProperties", v) }
    end

    private def compile_array : Nil
      prefix = list("prefixItems").try &.map_with_index { |v, i| sub("prefixItems/#{i}", v) }
      items = @schema["items"]?
      if items && (legacy = items.as_a?)
        prefix = legacy.map_with_index { |v, i| sub("items/#{i}", v) }
        items = @schema["additionalItems"]?
        rest = items.try { |v| sub("additionalItems", v) }
      else
        rest = items.try { |v| sub("items", v) }
      end
      @keywords << ItemsKeyword.new(@location, prefix || [] of Node, rest) if prefix || rest
      if contains = @schema["contains"]?
        @keywords << ContainsKeyword.new(@location, sub("contains", contains), count("minContains") || 1_i64, count("maxContains"))
      end
      min, max = count("minItems"), count("maxItems")
      @keywords << SizeKeyword.new(@location, :items, min, max) if min || max
      @keywords << UniqueKeyword.new(@location) if @schema["uniqueItems"]?.try(&.as_bool?)
      @unevaluated_items = @schema["unevaluatedItems"]?.try { |v| sub("unevaluatedItems", v) }
    end

    private def compile_number : Nil
      min, max = number("minimum"), number("maximum")
      xmin, xmax = number("exclusiveMinimum"), number("exclusiveMaximum")
      multiple = number("multipleOf")
      if min || max || xmin || xmax || multiple
        @keywords << RangeKeyword.new(@location, min, max, xmin, xmax, multiple)
      end
    end

    private def compile_string : Nil
      min, max = count("minLength"), count("maxLength")
      @keywords << SizeKeyword.new(@location, :length, min, max) if min || max
      if @registry.check_patterns? && (pattern = string("pattern"))
        @keywords << PatternKeyword.new(@location, regex(pattern))
      end
      if @registry.assert_formats? && (format = @schema["format"]?.try(&.as_s?)) && FormatKeyword.known?(format)
        @keywords << FormatKeyword.new(@location, format)
      end
    end

    private def compile_applicators : Nil
      if ref = string("$ref")
        @keywords << RefKeyword.new(@location, @registry.resolve(Schema.resolve_uri(@base, ref)))
      end
      {"allOf", "anyOf", "oneOf"}.each do |key|
        next unless schemas = list(key)
        nodes = schemas.map_with_index { |v, i| sub("#{key}/#{i}", v) }
        @keywords << CombinatorKeyword.new(@location, key, nodes)
      end
      if negated = @schema["not"]?
        @keywords << NotKeyword.new(@location, sub("not", negated))
      end
      if condition = @schema["if"]?
        if_then = @schema["then"]?.try { |v| sub("then", v) }
        if_else = @schema["else"]?.try { |v| sub("else", v) }
        @keywords << ConditionKeyword.new(@location, sub("if", condition), if_then, if_else)
      end
    end

    private def regex(pattern : String) : Regex
      Regex.new(pattern)
    rescue ex : ArgumentError
      raise InvalidSchemaError.new("Invalid pattern #{pattern.inspect} at #{@location}: #{ex.message}")
    end
  end

  private abstract class Keyword
    def initialize(@location : String)
    end

    abstract def check(value : JSON::Any, path : Path, errors : Array(Error)?, seen : Set(String | Int32)?) : Bool

    # The nodes this keyword applies to the value itself, rather than to a part of it.
    def in_place : Array(Node)
      [] of Node
    end

    protected def fail(path : Path, errors : Array(Error)?, keyword : String, message : String) : Bool
      errors << Error.new(path.to_s, "#{@location}/#{keyword}", keyword, message) if errors
      false
    end

    protected def child(node : Node, value : JSON::Any, token : String | Int32, path : Path, errors : Array(Error)?) : Bool
      path.push(token)
      ok = node.check(value, path, errors, nil)
      path.pop
      ok
    end
  end

  private class TypeKeyword < Keyword
    def initialize(location : String, @names : Array(String))
      super(location)
    end

    def check(value, path, errors, seen) : Bool
      return true if @names.any? { |name| matches?(name, value.raw) }
      fail(path, errors, "type", "Expected #{@names.join(" or ")}")
    end

    private def matches?(name : String, raw) : Bool
      case name
      when "null"    then raw.nil?
      when "boolean" then raw.is_a?(Bool)
      when "object"  then raw.is_a?(Hash)
      when "array"   then raw.is_a?(Array)
      when "string"  then raw.is_a?(String)
      when "number"  then raw.is_a?(Int64 | Float64)
      when "integer" then raw.is_a?(Int64) || (raw.is_a?(Float64) && raw.finite? && raw == raw.trunc)
      else                false
      end
    end
  end

  private class EnumKeyword < Keyword
    def initialize(location : String, @values : Array(JSON::Any))
      super(location)
    end

    def check(value, path, errors, seen) : Bool
      return true if @values.includes?(value)
      fail(path, errors, "enum", "Expected one of #{@values.map(&.to_json).join(", ")}")
    end
  end

  private class ConstKeyword < Keyword
    def initialize(location : String, @value : JSON::Any)
      super(location)
    end

    def check(value, path, errors, seen) : Bool
      return true if value == @value
      fail(path, errors, "const", "Expected #{@value.to_json}")
    end
  end

  private class PropertiesKeyword < Keyword
    def initialize(location : String, @properties : Hash(String, Node), @patterns : Array({Regex, Node}), @additional : Node?)
      super(location)
    end

    def check(value, path, errors, seen) : Bool
      hash = value.as_h? || return true
      ok = true
      hash.each do |key, item|
        matched = false
        if node = @properties[key]?
          matched = true
          ok = false unless child(node, item, key, path, errors)
        end
        @patterns.each do |(regex, node)|
          next unless Schema.matches?(regex, key)
          matched = true
          ok = false unless child(node, item, key, path, errors)
        end
        if !matched && (additional = @additional)
          matched = true
          path.push(key)
          unless additional.check(item, path, nil, nil)
            ok = false
            if errors
              errors << Error.new(path.to_s, "#{@location}/additionalProperties", "additionalProperties",
                "Property #{key.inspect} is not allowed")
              additional.check(item, path, errors, nil) unless additional.rejects_all?
            end
          end
          path.pop
        end
        seen << key if matched && seen
        return false if !ok && errors.nil?
      end
      ok
    end
  end

  private class RequiredKeyword < Keyword
    def initialize(location : String, @names : Array(String))
      super(location)
    end

    def check(value, path, errors, seen) : Bool
      hash = value.as_h? || return true
      ok = true
      @names.each do |name|
        next if hash.has_key?(name)
        return false unless errors
        ok = fail(path, errors, "required", "Missing required property #{name.inspect}")
      end
      ok
    end
  end

  private class DependentRequiredKeyword < Keyword
    def initialize(location : String, @key : String, @names : Array(String))
      super(location)
    end

    def check(value, path, errors, seen) : Bool
      hash = value.as_h? || return true
      return true unless hash.has_key?(@key)
      missing = @names.reject { |name| hash.has_key?(name) }
      return true if missing.empty?
      fail(path, errors, "dependentRequired", "Property #{@key.inspect} requires #{missing.map(&.inspect).join(", ")}")
    end
  end

  private class DependentSchemasKeyword < Keyword
    def initialize(location : String, @key : String, @node : Node)
      super(location)
    end

    def in_place : Array(Node)
      [@node]
    end

    def check(value, path, errors, seen) : Bool
      return true unless (hash = value.as_h?) && hash.has_key?(@key)
      @node.check(value, path, errors, seen)
    end
  end

  private class PropertyNamesKeyword < Keyword
    def initialize(location : String, @node : Node)
      super(location)
    end

    def check(value, path, errors, seen) : Bool
      hash = value.as_h? || return true
      bad = hash.each_key.reject { |key| @node.check(JSON::Any.new(key), path, nil, nil) }.to_a
      return true if bad.empty?
      fail(path, errors, "propertyNames", "Invalid property name #{bad.map(&.inspect).join(", ")}")
    end
  end

  private class SizeKeyword < Keyword
    def initialize(location : String, @kind : Symbol, @min : Int64?, @max : Int64?)
      super(location)
    end

    def check(value, path, errors, seen) : Bool
      size = case @kind
             when :properties then value.as_h?.try(&.size)
             when :items      then value.as_a?.try(&.size)
             else                  value.as_s?.try(&.size)
             end
      return true unless size
      if (min = @min) && size < min
        return fail(path, errors, "min#{name}", "Expected at least #{min} #{noun}")
      end
      if (max = @max) && size > max
        return fail(path, errors, "max#{name}", "Expected at most #{max} #{noun}")
      end
      true
    end

    private def name : String
      case @kind
      when :properties then "Properties"
      when :items      then "Items"
      else                  "Length"
      end
    end

    private def noun : String
      case @kind
      when :properties then "properties"
      when :items      then "items"
      else                  "characters"
      end
    end
  end

  private class ItemsKeyword < Keyword
    def initialize(location : String, @prefix : Array(Node), @rest : Node?)
      super(location)
    end

    def check(value, path, errors, seen) : Bool
      array = value.as_a? || return true
      ok = true
      array.each_with_index do |item, i|
        node = @prefix[i]? || @rest || break
        seen << i if seen
        next if child(node, item, i, path, errors)
        return false unless errors
        ok = false
      end
      ok
    end
  end

  private class ContainsKeyword < Keyword
    def initialize(location : String, @node : Node, @min : Int64, @max : Int64?)
      super(location)
    end

    def check(value, path, errors, seen) : Bool
      array = value.as_a? || return true
      matches = 0
      array.each_with_index do |item, i|
        next unless @node.check(item, path, nil, nil)
        matches += 1
        seen << i if seen
      end
      return fail(path, errors, "contains", "Expected at least #{@min} matching items") if matches < @min
      if (max = @max) && matches > max
        return fail(path, errors, "maxContains", "Expected at most #{max} matching items")
      end
      true
    end
  end

  private class UniqueKeyword < Keyword
    def check(value, path, errors, seen) : Bool
      array = value.as_a? || return true
      array.each_with_index do |item, i|
        (i + 1...array.size).each do |j|
          next unless item == array[j]
          return fail(path, errors, "uniqueItems", "Items #{i} and #{j} are equal")
        end
      end
      true
    end
  end

  private class RangeKeyword < Keyword
    def initialize(location : String, @min : Float64?, @max : Float64?, @xmin : Float64?, @xmax : Float64?, @multiple : Float64?)
      super(location)
    end

    def check(value, path, errors, seen) : Bool
      raw = value.raw
      number = case raw
               when Int64   then raw.to_f
               when Float64 then raw
               else              return true
               end
      if (min = @min) && number < min
        return fail(path, errors, "minimum", "Expected at least #{format(min)}")
      end
      if (max = @max) && number > max
        return fail(path, errors, "maximum", "Expected at most #{format(max)}")
      end
      if (xmin = @xmin) && number <= xmin
        return fail(path, errors, "exclusiveMinimum", "Expected more than #{format(xmin)}")
      end
      if (xmax = @xmax) && number >= xmax
        return fail(path, errors, "exclusiveMaximum", "Expected less than #{format(xmax)}")
      end
      if (multiple = @multiple) && !multiple_of?(number, multiple)
        return fail(path, errors, "multipleOf", "Expected a multiple of #{format(multiple)}")
      end
      true
    end

    private def multiple_of?(number : Float64, multiple : Float64) : Bool
      quotient = number / multiple
      (quotient - quotient.round).abs <= 1e-9 * quotient.abs.clamp(1.0, nil)
    end

    private def format(number : Float64) : String
      number == number.trunc && number.abs < 1e15 ? number.to_i64.to_s : number.to_s
    end
  end

  private class PatternKeyword < Keyword
    def initialize(location : String, @regex : Regex)
      super(location)
    end

    def check(value, path, errors, seen) : Bool
      string = value.as_s? || return true
      return true if Schema.matches?(@regex, string)
      fail(path, errors, "pattern", "Expected to match #{@regex.source.inspect}")
    end
  end

  private class FormatKeyword < Keyword
    private DATE     = /\A(\d{4})-(\d{2})-(\d{2})\z/
    private TIME     = /\A(\d{2}):(\d{2}):(\d{2})(\.\d+)?([Zz]|[+-](\d{2}):(\d{2}))\z/
    private EMAIL    = /\A[^@\s]+@[^@\s]+\z/
    private SCHEME   = /\A[A-Za-z][A-Za-z0-9+.\-]*:[^\s]*\z/
    private URI_REF  = /\A[^\s<>"{}|\\^`]*\z/
    private UUID     = /\A[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\z/
    private IPV4     = /\A(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}\z/
    private HOSTNAME = /\A(?=.{1,253}\z)[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*\z/
    private NAMES    = {"date-time", "date", "time", "email", "uri", "uri-reference", "uuid", "ipv4", "ipv6", "hostname", "regex"}

    def self.known?(name : String) : Bool
      NAMES.includes?(name)
    end

    def initialize(location : String, @name : String)
      super(location)
    end

    def check(value, path, errors, seen) : Bool
      string = value.as_s? || return true
      return true if valid?(string)
      fail(path, errors, "format", "Expected a valid #{@name}")
    end

    private def valid?(string : String) : Bool
      case @name
      when "date-time"
        date, separator, time = string.partition(/[Tt ]/)
        !separator.empty? && date?(date) && time?(time)
      when "date"          then date?(string)
      when "time"          then time?(string)
      when "email"         then EMAIL.matches?(string)
      when "uri"           then SCHEME.matches?(string) && URI_REF.matches?(string)
      when "uri-reference" then URI_REF.matches?(string)
      when "uuid"          then UUID.matches?(string)
      when "ipv4"          then IPV4.matches?(string)
      when "ipv6"          then ipv6?(string)
      when "hostname"      then HOSTNAME.matches?(string)
      when "regex"         then Regex.error?(string).nil?
      else                      true
      end
    end

    private def date?(string : String) : Bool
      return false unless m = DATE.match(string)
      year, month, day = m[1].to_i, m[2].to_i, m[3].to_i
      return false unless 1 <= month <= 12
      1 <= day <= Time.days_in_month(year.clamp(1, 9999), month)
    end

    private def time?(string : String) : Bool
      return false unless m = TIME.match(string)
      hour, minute, second = m[1].to_i, m[2].to_i, m[3].to_i
      offset_ok = m[6]?.nil? || (m[6].to_i <= 23 && m[7].to_i <= 59)
      hour <= 23 && minute <= 59 && second <= 60 && offset_ok
    end

    private def ipv6?(string : String) : Bool
      head, compressed, tail = string.partition("::")
      groups = ->(part : String) { part.empty? ? [] of String : part.split(':') }
      parts = groups.call(head) + groups.call(tail)
      if (last = parts.last?) && last.includes?('.')
        return false unless IPV4.matches?(last)
        parts[-1] = "0"
        parts << "0"
      end
      return false unless parts.all? { |part| part.matches?(/\A[0-9a-fA-F]{1,4}\z/) }
      return false if tail.includes?("::")
      compressed.empty? ? parts.size == 8 : parts.size < 8
    end
  end

  private class RefKeyword < Keyword
    def initialize(location : String, @node : Node)
      super(location)
    end

    def in_place : Array(Node)
      [@node]
    end

    def check(value, path, errors, seen) : Bool
      @node.check(value, path, errors, seen)
    end
  end

  private class CombinatorKeyword < Keyword
    def initialize(location : String, @kind : String, @nodes : Array(Node))
      super(location)
    end

    def in_place : Array(Node)
      @nodes
    end

    def check(value, path, errors, seen) : Bool
      case @kind
      when "allOf" then all_of(value, path, errors, seen)
      else              some_of(value, path, errors, seen)
      end
    end

    private def all_of(value, path, errors, seen) : Bool
      ok = true
      @nodes.each do |node|
        next if node.check(value, path, errors, seen)
        return false unless errors
        ok = false
      end
      ok
    end

    private def some_of(value, path, errors, seen) : Bool
      one = @kind == "oneOf"
      passed = 0
      found = seen && Set(String | Int32).new
      @nodes.each do |node|
        branch = found && Set(String | Int32).new
        next unless node.check(value, path, nil, branch)
        passed += 1
        found.concat(branch) if found && branch
        break if !one && !seen
        break if one && passed > 1 && !seen
      end
      if passed == 1 || (!one && passed > 0)
        seen.concat(found) if seen && found
        return true
      end
      return false unless errors
      if passed > 1
        return fail(path, errors, @kind, "Matches #{passed} schemas, expected exactly one")
      end
      report_closest(value, path, errors)
      false
    end

    # Reports the errors of the branch that came closest to matching.
    private def report_closest(value, path, errors : Array(Error)) : Nil
      best = nil
      best_score = {Int32::MAX, 0, Int32::MAX}
      @nodes.each do |node|
        branch = [] of Error
        node.check(value, path, branch, nil)
        here = path.to_s
        mismatches = branch.count { |error| mismatch?(error, here) }
        depth = branch.max_of? { |error| error.instance_location.count('/') } || 0
        score = {mismatches, -depth, branch.size}
        if (score <=> best_score) < 0
          best, best_score = branch, score
        end
      end
      errors << Error.new(path.to_s, "#{@location}/#{@kind}", @kind, "Does not match any allowed schema")
      # A branch meant for other values would only mislead.
      errors.concat(best) if best && best_score[0].zero?
    end

    # Returns true when *error* shows the branch is meant for other values: the value at *here*
    # has another type, or it or one of its properties fails a `const`. Errors deeper down mean
    # the branch fits and a nested value is wrong.
    private def mismatch?(error : Error, here : String) : Bool
      location = error.instance_location
      case error.keyword
      when "type"  then location == here
      when "const" then location == here || location.rpartition('/')[0] == here
      else              false
      end
    end
  end

  private class NotKeyword < Keyword
    def initialize(location : String, @node : Node)
      super(location)
    end

    def in_place : Array(Node)
      [@node]
    end

    def check(value, path, errors, seen) : Bool
      return true unless @node.check(value, path, nil, nil)
      fail(path, errors, "not", "Must not match the excluded schema")
    end
  end

  private class ConditionKeyword < Keyword
    def initialize(location : String, @if : Node, @then : Node?, @else : Node?)
      super(location)
    end

    def in_place : Array(Node)
      [@if, @then, @else].compact
    end

    def check(value, path, errors, seen) : Bool
      branch = seen && Set(String | Int32).new
      if @if.check(value, path, nil, branch)
        ok = @then.try(&.check(value, path, errors, branch)) != false
      else
        branch.try &.clear
        ok = @else.try(&.check(value, path, errors, branch)) != false
      end
      seen.concat(branch) if ok && seen && branch
      ok
    end
  end
end
