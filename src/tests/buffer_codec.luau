--!strict
-- Validates proto.json.setBufferCodec: bytes are base64 in JSON until it is called, and after that
-- every bytes field is written and read by the functions passed to it.
local tests = require("./tests")

local proto = require("./samples/proto")

local any = require("./samples/google/protobuf/any")
local wrappers = require("./samples/google/protobuf/wrappers")

local buffer_codec = require("./samples/buffer_codec")

local assertEquals = tests.assertEquals
local describe = tests.describe
local it = tests.it

local Container = buffer_codec.Container
local Inner = buffer_codec.Inner

-- Taken before any codec is set, to check that these still reach a codec set afterwards.
local serializeBuffer = proto.json.serializeBuffer
local deserializeBuffer = proto.json.deserializeBuffer

-- Every bytes value createContainer uses, as base64.
local BASE64 = {
	["single"] = "c2luZ2xl",
	["maybe"] = "bWF5YmU=",
	["item one"] = "aXRlbSBvbmU=",
	["item two"] = "aXRlbSB0d28=",
	["entry"] = "ZW50cnk=",
	["payload"] = "cGF5bG9hZA==",
	["inner"] = "aW5uZXI=",
	["inner item"] = "aW5uZXIgaXRlbQ==",
	["inner entry"] = "aW5uZXIgZW50cnk=",
	["packed"] = "cGFja2Vk",
}

-- How many bytes values createContainer holds.
local BYTES_FIELDS = 10

-- Bytes in every position a message can hold them, apart from google.protobuf.BytesValue.
local function createContainer(): buffer_codec.Container
	return Container.new({
		single = buffer.fromstring("single"),
		maybe = buffer.fromstring("maybe"),
		items = { buffer.fromstring("item one"), buffer.fromstring("item two") },
		entries = { key = buffer.fromstring("entry") },
		payload = { type = "case_bytes", value = buffer.fromstring("payload") },
		inner = Inner.new({ data = buffer.fromstring("inner") }),
		inner_items = { Inner.new({ data = buffer.fromstring("inner item") }) },
		inner_entries = { key = Inner.new({ data = buffer.fromstring("inner entry") }) },
		packed = any.Any.pack(Inner.new({ data = buffer.fromstring("packed") }) :: any, "type.googleapis.com"),
	})
end

-- The JSON of createContainer, given how a bytes value is written.
local function createContainerJson(write: (text: string) -> string): { [string]: any }
	return {
		single = write("single"),
		maybe = write("maybe"),
		items = { write("item one"), write("item two") },
		entries = { key = write("entry") },
		caseBytes = write("payload"),
		inner = { data = write("inner") },
		innerItems = { { data = write("inner item") } },
		innerEntries = { key = { data = write("inner entry") } },
		packed = {
			["@type"] = "type.googleapis.com/buffer_codec.Inner",
			data = write("packed"),
		},
	}
end

local function writeBase64(text: string): string
	return BASE64[text]
end

-- A codec that is plainly not base64, and that remembers what it was given.
local serialized: { buffer } = {}
local deserialized: { string } = {}

local function toHex(input: buffer): string
	local digits = {}

	for offset = 0, buffer.len(input) - 1 do
		table.insert(digits, string.format("%02x", buffer.readu8(input, offset)))
	end

	return "hex:" .. table.concat(digits)
end

local function fromHex(input: string): buffer
	assert(string.sub(input, 1, 4) == "hex:", "Not written by toHex")

	local output = buffer.create((#input - 4) / 2)

	for offset = 0, buffer.len(output) - 1 do
		local digits = string.sub(input, 5 + offset * 2, 6 + offset * 2)
		buffer.writeu8(output, offset, (assert(tonumber(digits, 16), "Not written by toHex")))
	end

	return output
end

local function writeHex(text: string): string
	return toHex(buffer.fromstring(text))
end

local function setHexCodec()
	table.clear(serialized)
	table.clear(deserialized)

	proto.json.setBufferCodec(function(input: buffer): string
		table.insert(serialized, input)
		return toHex(input)
	end, function(input: string): buffer
		table.insert(deserialized, input)
		return fromHex(input)
	end)
end

-- A base64 that shares nothing with the one in the runtime.
local ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local function sextetToCharacter(sextet: number): string
	return string.sub(ALPHABET, sextet + 1, sextet + 1)
end

local function characterToSextet(character: string): number
	if character == "=" then
		return 0
	end

	return assert(string.find(ALPHABET, character, 1, true), "Not base64") - 1
end

local function toBase64(input: buffer): string
	local length = buffer.len(input)
	local characters = {}

	for offset = 0, length - 1, 3 do
		local remaining = length - offset

		local triple = buffer.readu8(input, offset) * 0x10000
			+ (if remaining > 1 then buffer.readu8(input, offset + 1) else 0) * 0x100
			+ (if remaining > 2 then buffer.readu8(input, offset + 2) else 0)

		table.insert(characters, sextetToCharacter(triple // 0x40000))
		table.insert(characters, sextetToCharacter(triple // 0x1000 % 0x40))
		table.insert(characters, if remaining > 1 then sextetToCharacter(triple // 0x40 % 0x40) else "=")
		table.insert(characters, if remaining > 2 then sextetToCharacter(triple % 0x40) else "=")
	end

	return table.concat(characters)
end

local function fromBase64(input: string): buffer
	local padding = if string.sub(input, -2) == "==" then 2 elseif string.sub(input, -1) == "=" then 1 else 0
	local length = #input / 4 * 3 - padding
	local output = buffer.create(length)

	for group = 0, #input / 4 - 1 do
		local triple = 0
		for index = 1, 4 do
			local position = group * 4 + index
			triple = triple * 0x40 + characterToSextet(string.sub(input, position, position))
		end

		local offset = group * 3
		buffer.writeu8(output, offset, triple // 0x10000)

		if offset + 1 < length then
			buffer.writeu8(output, offset + 1, triple // 0x100 % 0x100)
		end

		if offset + 2 < length then
			buffer.writeu8(output, offset + 2, triple % 0x100)
		end
	end

	return output
end

-- Bytes of every length around the groups of three that base64 works in, holding every byte value,
-- and one long enough to span several of the chunks the runtime's base64 builds its output in.
local function createManyBytes(): buffer_codec.Container
	local items = {}

	for length = 0, 64 do
		local item = buffer.create(length)
		for offset = 0, length - 1 do
			buffer.writeu8(item, offset, (length * 31 + offset * 7) % 256)
		end

		table.insert(items, item)
	end

	local long = buffer.create(10000)
	for offset = 0, buffer.len(long) - 1 do
		buffer.writeu8(long, offset, offset % 256)
	end

	table.insert(items, long)

	return Container.new({ items = items })
end

describe("bytes in JSON", function()
	describe("before a codec is set", function()
		it("should be written as base64", function()
			assertEquals(createContainer():jsonEncode(), createContainerJson(writeBase64))
		end)

		it("should be read as base64", function()
			assertEquals(Container.jsonDecode(createContainerJson(writeBase64)), createContainer())
		end)

		it("should use the standard alphabet", function()
			local inner = Inner.new({ data = buffer.fromstring(string.char(0, 255, 254)) })

			assertEquals(inner:jsonEncode(), { data = "AP/+" })
			assertEquals(Inner.jsonDecode({ data = "AP/+" }), inner)
		end)
	end)

	describe("after a codec is set", function()
		it("should all be written by the function passed", function()
			setHexCodec()

			assertEquals(createContainer():jsonEncode(), createContainerJson(writeHex))
			assertEquals(#serialized, BYTES_FIELDS)
			assertEquals(#deserialized, 0)
		end)

		it("should all be read by the function passed", function()
			setHexCodec()

			assertEquals(Container.jsonDecode(createContainerJson(writeHex)), createContainer())
			assertEquals(#deserialized, BYTES_FIELDS)
			assertEquals(#serialized, 0)
		end)

		it("should be read by it under a field's proto name as well as its JSON name", function()
			setHexCodec()

			local json = createContainerJson(writeHex)
			json.case_bytes, json.caseBytes = json.caseBytes, nil
			json.inner_items, json.innerItems = json.innerItems, nil
			json.inner_entries, json.innerEntries = json.innerEntries, nil

			assertEquals(Container.jsonDecode(json), createContainer())
			assertEquals(#deserialized, BYTES_FIELDS)
		end)

		it("should reach it through functions taken from proto.json earlier", function()
			setHexCodec()

			assertEquals(serializeBuffer(buffer.fromstring("early")), writeHex("early"))
			assertEquals(deserializeBuffer(writeHex("early")), buffer.fromstring("early"))
		end)
	end)

	describe("with a correct base64 passed", function()
		it("should be the same text as the default", function()
			proto.json.setBufferCodec()
			local default = createManyBytes():jsonEncode()
			local defaultContainer = createContainer():jsonEncode()

			proto.json.setBufferCodec(toBase64, fromBase64)

			assertEquals(createManyBytes():jsonEncode(), default)
			assertEquals(createContainer():jsonEncode(), defaultContainer)
			assertEquals(defaultContainer, createContainerJson(writeBase64))
		end)

		it("should read what the default wrote, and the default what it wrote", function()
			proto.json.setBufferCodec()
			local default = createManyBytes():jsonEncode()

			proto.json.setBufferCodec(toBase64, fromBase64)
			local passed = createManyBytes():jsonEncode()

			assertEquals(Container.jsonDecode(default), createManyBytes())

			proto.json.setBufferCodec()

			assertEquals(Container.jsonDecode(passed), createManyBytes())
		end)
	end)

	describe("with nil passed", function()
		it("should go back to base64 for both", function()
			setHexCodec()
			proto.json.setBufferCodec()

			assertEquals(createContainer():jsonEncode(), createContainerJson(writeBase64))
			assertEquals(Container.jsonDecode(createContainerJson(writeBase64)), createContainer())
			assertEquals(#serialized, 0)
			assertEquals(#deserialized, 0)
		end)

		it("should go back to base64 for that one only", function()
			proto.json.setBufferCodec(toHex, nil)

			assertEquals(createContainer():jsonEncode(), createContainerJson(writeHex))
			assertEquals(Container.jsonDecode(createContainerJson(writeBase64)), createContainer())

			proto.json.setBufferCodec(nil, fromHex)

			assertEquals(createContainer():jsonEncode(), createContainerJson(writeBase64))
			assertEquals(Container.jsonDecode(createContainerJson(writeHex)), createContainer())
		end)
	end)

	describe("in a google.protobuf.BytesValue", function()
		-- Its JSON is the bytes as they are and not base64 (see the TODO in wkt_json.luau), so there is
		-- nothing in it for a codec to take over.
		it("should not go through the codec", function()
			setHexCodec()

			local container = Container.new({
				wrapped = wrappers.BytesValue.new({ value = buffer.fromstring("wrapped") }),
			})

			local json = container:jsonEncode()

			assertEquals(json, { wrapped = "wrapped" })
			assertEquals(Container.jsonDecode(json), container)
			assertEquals(#serialized, 0)
			assertEquals(#deserialized, 0)
		end)
	end)
end)

tests.finish()
