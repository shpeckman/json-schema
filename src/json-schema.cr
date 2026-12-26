require "json"
require "uuid"
require "./json-schema/definitions"
require "./json-schema/document"
require "./json-schema/validator"
require "./json-schema/jsonl"

module JSON
  module Schema
    # pass a `JSON::Schema::Definitions` as `refs` to have nested JSON::Serializable
    # types and enums emitted as `$ref`s, with their definitions collected in `refs`
    def json_schema(openapi : Bool? = nil, refs : R = nil) forall R
      {% begin %}
        {% refs = R == Nil ? nil : "refs".id %}
        {% properties = {} of Nil => Nil %}
        {% for ivar in @type.instance_vars %}
          {% ann = ivar.annotation(::JSON::Field) %}
          {% unless ann && (ann[:ignore] || ann[:ignore_deserialize]) %}
            {% properties[((ann && ann[:key]) || ivar).id] = {ivar.type.resolve, (ann && ann[:converter]), (ann && ann.named_args), ivar.has_default_value?} %}
          {% end %}
        {% end %}

        # properties with a default value may be missing or null, as in `from_json`.
        # OpenAPI requires at least one entry, so `required` is left out when it's empty
        {% required = [] of String %}
        {% for key, details in properties %}
          {% unless details[0].nilable? || details[3] %}
            {% required << key.stringify %}
          {% end %}
        {% end %}

        {% if properties.empty? %}
          { type: "object" }
        {% else %}
          {type: "object",  properties: {
            {% for key, details in properties %}
              {% ivar = details[0] %}
              {% converter = details[1] %}
              {% args = details[2] %}
              {% nullable = details[3] && !ivar.nilable? %}
              {% members = ivar.union? ? ivar.union_types.reject { |type| type <= ::Nil } : [ivar] %}
              {% key_str = key.stringify %}
              {% key = key_str.includes?('@') || key_str.includes?('-') || key_str.includes?(' ') || key_str.starts_with?('$') ? key_str : key %}
              {% if converter && members.size == 1 && members[0] < Enum %}
                # we don't specify the type of the enum as we don't know what will be output
                # all we know is that it can be parsed as JSON
                {{key}}: { enum: [
                  {% for const in members[0].constants %}
                    JSON.parse({{converter.resolve}}.to_json({{members[0].name}}::{{const}}).as(String)),
                  {% end %}
                  {% if nullable || ivar.nilable? %}
                    JSON::Any.new(nil),
                  {% end %}
                ]},
              {% else %}
                {{key}}: openapi ? ::JSON::Schema.introspect({{ivar.name}}, {{args}}, true, {{refs}}, {{nullable}}) : ::JSON::Schema.introspect({{ivar.name}}, {{args}}, nil, {{refs}}, {{nullable}}),
              {% end %}
            {% end %}
          }{% unless required.empty? %}, required: [
              {% for key in required %}
                {{key}},
              {% end %}
            ] of String{% end %}
          }
        {% end %}
      {% end %}
    end

    # `refs`, when provided, is an expression that evaluates to a `JSON::Schema::Definitions`.
    # `nullable` has the schema accept null too, whether or not the type does
    macro introspect(klass, args = nil, openapi = nil, refs = nil, nullable = false)
      {% format_hint = (args && args[:format]) %}
      {% type_override = (args && args[:type]) %}
      {% pattern = (args && args[:pattern]) %}
      {% description = (args && args[:description]) %}

      # the arguments that only constrain strings, and those that only constrain numbers
      {% string_keywords = {} of Nil => Nil %}
      {% for pair in { {:pattern, :pattern}, {:min_length, :minLength}, {:max_length, :maxLength} } %}
        {% if args && args[pair[0]] %}{% string_keywords[pair[1]] = args[pair[0]] %}{% end %}
      {% end %}
      {% number_keywords = {} of Nil => Nil %}
      {% for pair in { {:multiple_of, :multipleOf}, {:minimum, :minimum}, {:exclusive_minimum, :exclusiveMinimum}, {:maximum, :maximum}, {:exclusive_maximum, :exclusiveMaximum} } %}
        {% if args && args[pair[0]] %}{% number_keywords[pair[1]] = args[pair[0]] %}{% end %}
      {% end %}
      # OpenAPI 3.0 exclusive bounds are booleans that apply to minimum / maximum
      {% if !openapi.nil? %}
        {% for pair in { {:minimum, :exclusiveMinimum}, {:maximum, :exclusiveMaximum} } %}
          {% if number_keywords[pair[1]] %}
            {% number_keywords[pair[0]] = number_keywords[pair[1]] %}
            {% number_keywords[pair[1]] = true %}
          {% end %}
        {% end %}
      {% end %}

      {% arg_name = klass.stringify %}
      {% if !arg_name.starts_with?("Union") && arg_name.includes?("|") %}
        ::JSON::Schema.introspect(Union({{klass}}), {{args}}, {{openapi}}, {{refs}}, {{nullable}})
      {% else %}
        {% klass = klass.resolve %}
        {% klass_name = klass.name(generic_args: false) %}
        {% nillable = klass.nilable? %}
        {% referenced = refs && (klass < Enum || klass.ancestors.includes?(JSON::Serializable)) %}

        {% members = klass.union? ? klass.union_types.reject { |type| type <= ::Nil } : [klass] %}
        {% accepts_any = members.any? { |type| type <= ::JSON::Any } %}

        # the type and format a property with one type has by itself, null aside.
        # A structured type has more to its schema than keywords: items, properties, enum values
        {% own_type = nil %}
        {% own_format = nil %}
        {% structured = false %}
        {% single = members.size == 1 ? members[0] : ::Nil %}
        {% if single <= ::Nil %}
        {% elsif single <= ::String || single <= ::Symbol %}
          {% own_type = "string" %}
        {% elsif single <= ::Bool %}
          {% own_type = "boolean" %}
        {% elsif single <= ::Int || single <= ::Float %}
          {% own_type = single <= ::Int ? "integer" : "number" %}
          {% own_format = single.stringify %}
        {% elsif single <= ::Time %}
          {% own_type = "string" %}
          {% own_format = "date-time" %}
        {% elsif single <= ::UUID %}
          {% own_type = "string" %}
          {% own_format = "uuid" %}
        {% else %}
          {% structured = true %}
          {% if single <= ::Array || single <= ::Set || single <= ::Tuple %}
            {% own_type = "array" %}
          {% elsif single < ::Enum %}
            {% own_type = "string" %}
          {% else %}
            {% own_type = "object" %}
          {% end %}
        {% end %}
        # a structured type keeps its schema when the `type` only repeats what it is
        {% replaced = type_override && (members.size > 1 || (own_type && !(structured && type_override == own_type))) %}

        {% if accepts_any || replaced %}
          # only the arguments say what validates: `JSON::Any` accepts everything, null included,
          # and a `type` replaces the schema of the property, along with the format that comes with it
          {% keywords = {} of Nil => Nil %}
          {% if type_override %}{% keywords[:type] = type_override %}{% end %}
          {% if format_hint %}
            {% keywords[:format] = format_hint %}
          {% elsif own_format && type_override == own_type %}
            {% keywords[:format] = own_format %}
          {% end %}
          {% for keyword, value in string_keywords %}{% keywords[keyword] = value %}{% end %}
          {% for keyword, value in number_keywords %}{% keywords[keyword] = value %}{% end %}
          {% add_null = type_override && (nullable || nillable) %}
          {% if add_null && openapi.nil? %}
            { anyOf: {
              { {% for keyword, value in keywords %}{{keyword.id}}: {{value}}, {% end %} },
              { type: "null" },
            }{% if description %}, description: {{description}}{% end %} }
          {% else %}
            {% if add_null %}{% keywords[:nullable] = true %}{% end %}
            {% if description %}{% keywords[:description] = description %}{% end %}
            {% if keywords.empty? %}
              ::NamedTuple.new
            {% else %}
              { {% for keyword, value in keywords %}{{keyword.id}}: {{value}}, {% end %} }
            {% end %}
          {% end %}
        {% elsif nullable && !nillable %}
          ::JSON::Schema.introspect(Union({{klass}}, Nil), {{args}}, {{openapi}}, {{refs}})
        {% elsif klass <= Array || klass <= Set %}
          {% if klass.type_vars.size == 1 %}
            %has_items = ::JSON::Schema.introspect({{klass.type_vars[0]}}, nil, {{openapi}}, {{refs}})
            {type: "array"{% if description %}, description: {{description}}{% end %}, items: %has_items}
          {% else %}
            # handle inheritance (no access to type_var / unknown value)
            %klass = {{klass.ancestors[0]}}
            %klass.responds_to?(:json_schema) ? %klass.json_schema({{openapi}}) : { type: "array"{% if description %}, description: {{description}}{% end %} }
          {% end %}
        {% elsif klass.union? && !openapi.nil? && nillable && klass.union_types.size == 2 %}
          {% for type in klass.union_types %}
            {% if type.stringify != "Nil" %}
              {% if refs && (type < Enum || type.ancestors.includes?(JSON::Serializable)) %}
                {{refs}}.reference({{type}}, {{openapi}}, nullable: true, description: {{description}})
              {% else %}
                JSON.parse(::JSON::Schema.introspect({{type}}, {{args}}, {{openapi}}, {{refs}}).to_json[0..-2] + %(,"nullable":true}))
              {% end %}
            {% end %}
          {% end %}
        {% elsif klass.union? %}
          # the description applies to the property as a whole, the other arguments
          # to the members they concern, which `introspect` works out for each of them
          {% if description %}{% args[:description] = nil %}{% end %}
          # except for the format, which is only meant for one kind of member
          {% formatted = members %}
          {% if format_hint && members.size > 1 %}
            {% if format_hint.stringify =~ /^"(u?int\d*|float\d*|double|decimal)"$/i %}
              {% formatted = members.select { |type| type <= ::Int || type <= ::Float } %}
            {% else %}
              {% formatted = members.select { |type| type <= ::String || type <= ::Symbol } %}
              {% if formatted.empty? %}
                {% formatted = members.select { |type| type <= ::Time || type <= ::UUID } %}
              {% end %}
            {% end %}
            {% if formatted.empty? %}{% formatted = members %}{% end %}
          {% end %}
          # OpenAPI 3.0 only applies nullable alongside a type, so each member is made nullable
          { anyOf: {
            {% for type in klass.union_types %}
              {% if format_hint %}{% args[:format] = formatted.includes?(type) ? format_hint : nil %}{% end %}
              {% if openapi.nil? %}
                ::JSON::Schema.introspect({{type}}, {{type <= ::Nil ? nil : args}}, {{openapi}}, {{refs}}),
              {% elsif type.stringify != "Nil" %}
                ::JSON::Schema.introspect({{ nillable ? "Union(#{type}, Nil)".id : type }}, {{args}}, {{openapi}}, {{refs}}),
              {% end %}
            {% end %}
          }{% if description %}, description: {{description}}{% end %} }
        {% elsif klass_name.starts_with? "Tuple(" %}
          {% if openapi.nil? %}
            %has_items = {
              {% for generic in klass.type_vars %}
                ::JSON::Schema.introspect({{generic}}, nil, {{openapi}}, {{refs}}),
              {% end %}
            }
            {type: "array"{% if description %}, description: {{description}}{% end %}, prefixItems: %has_items, items: false, minItems: {{klass.type_vars.size}}, maxItems: {{klass.type_vars.size}}}
          {% else %}
            # OpenAPI 3.0 doesn't support positional items, any of the member types is allowed
            %has_items = ::JSON::Schema.introspect(Union({{klass.type_vars.splat}}), nil, {{openapi}}, {{refs}})
            {type: "array"{% if description %}, description: {{description}}{% end %}, items: %has_items, minItems: {{klass.type_vars.size}}, maxItems: {{klass.type_vars.size}}}
          {% end %}
        {% elsif klass_name.starts_with? "NamedTuple(" %}
          {% if klass.keys.empty? %}
            {type: "object"{% if description %}, description: {{description}}{% end %},  properties: {} of Symbol => Nil}
          {% else %}
            {% required = klass.keys.reject { |key| klass[key].resolve.nilable? }.map(&.id.stringify) %}
            {type: "object"{% if description %}, description: {{description}}{% end %},  properties: {
              {% for key in klass.keys %}
                {{key.id}}: ::JSON::Schema.introspect({{klass[key].resolve.name}}, nil, {{openapi}}, {{refs}}),
              {% end %}
            }{% unless required.empty? %}, required: [
                {% for key in required %}
                  {{key}},
                {% end %}
              ] of String{% end %}
            }
          {% end %}
        {% elsif referenced %}
          {{refs}}.reference({{klass}}, {{openapi}}, description: {{description}})
        {% elsif klass < Enum %}
          {type: "string",  enum: {{klass.constants.map(&.stringify.underscore)}}{% if description %}, description: {{description}}{% end %} }
        {% elsif klass <= String || klass <= Symbol %}
          { type: {{own_type}}{% if format_hint %}, format: {{format_hint}}{% end %}{% for keyword, value in string_keywords %}, {{keyword.id}}: {{value}}{% end %}{% if description %}, description: {{description}}{% end %} }
        {% elsif klass <= Bool %}
          { type: {{own_type}}{% if format_hint %}, format: {{format_hint}}{% end %}{% if description %}, description: {{description}}{% end %} }
        {% elsif klass <= Int || klass <= Float %}
          { type: {{own_type}}, format: {{format_hint || own_format}}{% for keyword, value in number_keywords %}, {{keyword.id}}: {{value}}{% end %}{% if description %}, description: {{description}}{% end %} }
        {% elsif klass <= Nil %}
          { type: {{type_override || "null"}}{% if description %}, description: {{description}}{% end %} }
        {% elsif klass <= Time %}
          { type: {{own_type}}, format: {{format_hint || own_format}}{% if pattern %}, pattern: {{pattern}}{% end %}{% if description %}, description: {{description}}{% end %} }
        {% elsif klass <= UUID %}
          { type: {{own_type}}, format: {{format_hint || own_format}}{% if pattern %}, pattern: {{pattern}}{% end %}{% if description %}, description: {{description}}{% end %} }
        {% elsif klass <= Hash %}
          {% if klass.type_vars.size == 2 %}
            { type: "object"{% if description %}, description: {{description}}{% end %}, additionalProperties: ::JSON::Schema.introspect({{klass.type_vars[1]}}, nil, {{openapi}}, {{refs}}) }
          {% else %}
            # As inheritance might include the type_vars it's hard to work them out
            %klass = {{klass.ancestors[0]}}
            %klass.responds_to?(:json_schema) ? %klass.json_schema({{openapi}}) : { type: "object"{% if description %}, description: {{description}}{% end %} }
          {% end %}
        {% elsif klass.ancestors.includes? JSON::Serializable %}
          %sch = {{klass}}.json_schema({{openapi}})
          {% if description %}
            %sch.merge({description: {{description}}})
          {% else %}
            %sch
          {% end %}
        {% else %}
          %klass = {{klass}}
          if %klass.responds_to?(:json_schema)
            %klass.json_schema({{openapi}})
          else
            # nothing is known about the type
            { type: "object"{% if description %}, description: {{description}}{% end %} }
          end
        {% end %}
      {% end %}
    end
  end

  module Serializable
    macro included
      extend JSON::Schema
    end
  end
end

# Inject helper into other common klasses
{% begin %}
  {% structs = {Nil, Bool, Int, Float, Symbol, Set, Tuple, NamedTuple, Enum, Time, UUID} %}
  {% for klass in structs %}
    struct ::{{klass}}
      def self.json_schema(openapi : Bool? = nil, refs : R = nil) forall R
        \{% begin %}
          \{% refs = R == Nil || @type < ::Enum ? nil : "refs".id %}
          openapi ? ::JSON::Schema.introspect(\{{@type}}, nil, true, \{{refs}}) : ::JSON::Schema.introspect(\{{@type}}, nil, nil, \{{refs}})
        \{% end %}
      end
    end
  {% end %}

  {% klasses = {Array, String, Hash} %}
  {% for klass in klasses %}
    class ::{{klass}}
      def self.json_schema(openapi : Bool? = nil, refs : R = nil) forall R
        \{% begin %}
        \{% refs = R == Nil ? nil : "refs".id %}
        openapi ? ::JSON::Schema.introspect(\{{@type}}, nil, true, \{{refs}}) : ::JSON::Schema.introspect(\{{@type}}, nil, nil, \{{refs}})
        \{% end %}
      end
    end
  {% end %}
{% end %}
