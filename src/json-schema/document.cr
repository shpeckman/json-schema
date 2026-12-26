module JSON::Schema
  # Returns the standalone schema of *type*, with nested types under `$defs`.
  #
  # Works for any type `.introspect` supports, including unions, generic types
  # and types that reference themselves.
  #
  # ```
  # JSON::Schema.document(Array(Int32)) # => {"type" => "array", "items" => {"type" => "integer", "format" => "Int32"}}
  # ```
  def self.document(type : T.class) : JSON::Any forall T
    refs = Definitions.new
    # `introspect` needs the type's name, a free variable does not resolve in it.
    root = {% begin %}JSON.parse(JSON::Schema.introspect({{ T }}, refs: refs).to_json){% end %}
    definitions = refs.resolve
    root.as_h["$defs"] = JSON::Any.new(definitions) unless definitions.empty?
    root
  end
end
