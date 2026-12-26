require "spec"
require "../src/json-schema"

enum TestEnum
  Option1
  Option2
end

class Example1
  include JSON::Serializable

  getter options : TestEnum
  getter string : String
  @[JSON::Field(format: "custom")]
  getter symbol : Symbol
  @[JSON::Field(converter: Time::EpochConverter, type: "integer", format: "Int64")]
  getter time : Time
  @[JSON::Field(minimum: 0, maximum: 100)]
  getter integer : Int32
  getter? bool : Bool
  getter null : Nil
  getter optional : Int64?
  getter hash : Hash(Symbol, String)
end

class Example2
  include JSON::Serializable

  getter sub_object : Example1
  getter array : Array(String | Int32)
  getter tuple : Tuple(String, Int32, Float64)
  getter named_tuple : NamedTuple(test: String, other: Int64)

  @[JSON::Field(description: "a string an int or a bool")]
  getter union_type : String | Int64 | Bool
end

class TestGenericInheritance < Hash(String, Int32)
end

class SuperArray < Array(Int32)
end

class Example3
  include JSON::Serializable
  @[JSON::Field(key: "@odata.context")]
  getter context : String

  @[JSON::Field(key: "@odata.count")]
  getter count : Int32

  @[JSON::Field(key: "@odata.nextLink")]
  getter next_link : String?

  getter hash : Hash(Symbol, String)
end

class Example4
  include JSON::Serializable

  @[JSON::Field(description: "A nested configuration block")]
  getter sub : Example1

  @[JSON::Field(description: "Mapping of category names to option lists")]
  getter categories : Hash(String, Array(String))
end

enum OtherEnum
  Option1
  Option2
end

struct RefItem
  include JSON::Serializable
  getter content : String
  getter kind : TestEnum
end

struct RefList
  include JSON::Serializable
  getter items : Array(RefItem)
  getter primary : RefItem?
  @[JSON::Field(description: "the featured item")]
  getter featured : RefItem
  getter other : OtherEnum
  getter lookup : Hash(String, RefItem)
end

struct RefPage(T)
  include JSON::Serializable
  getter page : Array(T)
  getter total : Int32
end

class RefTree
  include JSON::Serializable
  getter name : String
  getter children : Array(RefTree)
  getter parent : RefTree?
end

struct RefCustom
  include JSON::Serializable
  getter value : String

  def self.json_schema(openapi : Bool? = nil)
    {type: "string", description: "a custom schema"}
  end
end

abstract struct RefCustomBase
  include JSON::Serializable

  def self.json_schema(openapi : Bool? = nil)
    {type: "integer"}
  end
end

struct RefCustomChild < RefCustomBase
end

struct RefHolder
  include JSON::Serializable
  getter custom : RefCustom
  getter child : RefCustomChild
  getter optional : RefCustom?
end

# only the type names matter, `RefTagged(RefA::RefB, RefC)` vs `RefTagged(RefA, RefB::RefC)`
module RefA
  module RefB
  end
end

module RefB
  module RefC
  end
end

module RefC
end

struct RefTagged(T, U)
  include JSON::Serializable
  getter value : Int32
end

struct RefAmbiguous
  include JSON::Serializable
  getter one : RefTagged(RefA::RefB, RefC)
  getter two : RefTagged(RefA, RefB::RefC)
end

struct AllOptional
  include JSON::Serializable
  getter name : String?
  getter count : Int32?
end

struct OptionalUnionHolder
  include JSON::Serializable
  @[JSON::Field(description: "a ref, a string or nothing")]
  getter value : RefItem | String | Nil
end

struct Bounded
  include JSON::Serializable
  @[JSON::Field(exclusive_minimum: 0, exclusive_maximum: 10)]
  getter value : Int32
end

struct DefaultsExample
  include JSON::Serializable

  getter name : String
  getter count : Int32 = 3
  getter tags : Array(String) = [] of String
end

struct AllDefaultsExample
  include JSON::Serializable

  getter count : Int32 = 3
end

struct AnyExample
  include JSON::Serializable

  getter any : JSON::Any
  getter maybe : JSON::Any?
  getter mixed : JSON::Any | Array(JSON::Any)
  getter list : Array(JSON::Any)
  getter map : Hash(String, JSON::Any)

  @[JSON::Field(description: "free form")]
  getter described : JSON::Any?
end

struct DescribedNestedExample
  include JSON::Serializable

  @[JSON::Field(description: "nested")]
  getter nested : AllDefaultsExample
end

module TestEnumNumber
  def self.from_json(pull : JSON::PullParser) : TestEnum
    TestEnum.from_value(pull.read_int)
  end

  def self.to_json(value : TestEnum, json : JSON::Builder)
    json.number(value.value)
  end

  def self.to_json(value : TestEnum) : String
    value.value.to_s
  end
end

struct NullDefaultsExample
  include JSON::Serializable

  @[JSON::Field(minimum: 1, description: "how many")]
  getter count : Int32 = 3
  getter? flag : Bool = false
  getter mixed : String | Int32 = "a"
  getter kind : TestEnum = TestEnum::Option2
  @[JSON::Field(converter: TestEnumNumber)]
  getter number : TestEnum = TestEnum::Option2
  @[JSON::Field(converter: Time::EpochConverter, type: "integer", format: "Int64")]
  getter time : Time = Time.unix(5)
  @[JSON::Field(description: "nested")]
  getter nested : AllDefaultsExample = AllDefaultsExample.from_json("{}")
  getter any : JSON::Any = JSON::Any.new(1_i64)
  getter optional : Int32? = 4
end

struct NilableArgumentsExample
  include JSON::Serializable

  @[JSON::Field(minimum: 1, description: "how many")]
  getter count : Int32?
  @[JSON::Field(min_length: 2, pattern: "^a")]
  getter name : String?
  @[JSON::Field(converter: Time::EpochConverter, type: "integer", format: "Int64")]
  getter time : Time?
  @[JSON::Field(converter: TestEnumNumber)]
  getter number : TestEnum?
  @[JSON::Field(description: "nested")]
  getter nested : AllDefaultsExample?
  @[JSON::Field(description: "either")]
  getter mixed : String | Int32 | Nil
end

struct UnionArgumentsExample
  include JSON::Serializable

  @[JSON::Field(min_length: 2, pattern: "^a", minimum: 1, description: "name or number")]
  getter id : String | Int32
  @[JSON::Field(min_length: 2, minimum: 1)]
  getter optional : String | Int32 | Nil
  @[JSON::Field(minimum: 1)]
  getter fallback : String | Int32 = 5
  @[JSON::Field(exclusive_minimum: 0, maximum: 9)]
  getter bounded : Int32 | Float64 | Nil
  @[JSON::Field(format: "email")]
  getter contact : String | Int32 | Nil
  @[JSON::Field(format: "int64")]
  getter size : String | Int32 | Nil
  @[JSON::Field(format: "date")]
  getter day : Time | Bool | Nil
  @[JSON::Field(type: "integer", minimum: 1, description: "seconds")]
  getter typed : String | Int32
  @[JSON::Field(type: "integer", minimum: 1, description: "seconds")]
  getter typed_optional : String | Int32 | Nil
  @[JSON::Field(minimum: 1, description: "free form")]
  getter anything : JSON::Any | String | Nil
  @[JSON::Field(min_length: 2)]
  getter reference : AllDefaultsExample | String | Nil
end

struct TypeOverrideExample
  include JSON::Serializable

  @[JSON::Field(converter: Time::EpochConverter, type: "integer", minimum: 0)]
  getter time : Time

  @[JSON::Field(type: "string", pattern: "^[0-9]+$", max_length: 3, description: "digits")]
  getter number : Int32

  @[JSON::Field(converter: Time::EpochConverter, type: "integer", exclusive_minimum: 0)]
  getter optional : Time?

  @[JSON::Field(type: "integer", minimum: 1)]
  getter count : Int32 = 5
end

module CommaSeparated
  def self.from_json(pull : JSON::PullParser) : Array(String)
    pull.read_string.split(',')
  end

  def self.to_json(value : Array(String), json : JSON::Builder) : Nil
    json.string(value.join(','))
  end
end

struct OverriddenNested
  include JSON::Serializable

  getter id : Int32
end

struct StructureOverrideExample
  include JSON::Serializable

  @[JSON::Field(converter: CommaSeparated, type: "string", pattern: "^[a-z,]+$", description: "comma separated")]
  getter tags : Array(String)

  @[JSON::Field(converter: CommaSeparated, type: "string", min_length: 1)]
  getter optional : Array(String)?
end

struct StructureReplacedExample
  include JSON::Serializable

  @[JSON::Field(type: "string")]
  getter set : Set(Int32)

  @[JSON::Field(type: "string")]
  getter tuple : Tuple(Int32, String)

  @[JSON::Field(type: "string")]
  getter hash : Hash(String, Int32)

  @[JSON::Field(type: "string")]
  getter named : NamedTuple(id: Int32)

  @[JSON::Field(type: "string", format: "uri")]
  getter nested : OverriddenNested

  @[JSON::Field(type: "integer", description: "id")]
  getter optional : OverriddenNested?

  @[JSON::Field(type: "integer", minimum: 0)]
  getter level : TestEnum
end

struct StructureKeptExample
  include JSON::Serializable

  @[JSON::Field(type: "array")]
  getter list : Array(Int32)

  @[JSON::Field(type: "string")]
  getter level : TestEnum

  @[JSON::Field(type: "object")]
  getter nested : OverriddenNested
end
