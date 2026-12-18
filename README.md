`protoc-gen-luau` generates strictly typed Luau files from [Protobuf](https://protobuf.dev/) files.

To use, clone the repo and run `cargo install`. When you run `protoc`, add `--luau_out=path/to/protos`. For example, to export protos in `protos/` to `src/LuauProtos/`...

```
protoc -Iprotos --luau_out=src/LuauProtos
```

## Options
- Add `--luau_opt=roblox_imports=true` to indicate you are in a Roblox environment. This currently replaces `require`s from string requires to instance based requires. I'm not actually sure this is necessary anymore though.

- `--luau_opt=field_name_case=snake|camel` — Control Luau field names casing. If no option is passed, the default behavior is to keep the field name as written in the .proto file.

## API

### Messages
Suppose we have the following message:
```protobuf
message Pair {
	double x = 1;
	double y = 2;
}
```
The exported script will have the following:
- Exported type `Pair` representing the Pair class
- A `Pair` class with:
	- `Pair.new(partialFields): Pair`
		- `partialFields` in this case would be `{ x: number?, y: number? }`. Anything not specified will be defaulted as per Protobuf's rules.
	- `Pair:encode(): buffer`
		- Returns a buffer representing the serialized Protobuf.
	- `Pair.decode(input: buffer): Pair`
		- Deserializes a serialized Protobuf.
	- `Pair:jsonEncode(): { [string]: any }`
		- Returns a JSON encoded representation of the message as per Protobuf's rules.
	- `Pair.jsonDecode(input: { [string]: any }): Pair`
		- Deserializes a JSON encoded representation of the message as per Protobuf's rules.
	- `Pair.descriptor: proto.Descriptor`
		- A runtime representation of what the type is--just a struct with `{ name: string, fullName: string }`.

### Enums
If we have the following:
```protobuf
enum Kind {
	A = 0,
	B = 1,
	C = 2,
}
```
The exported script will export a type `Kind` that is a union string of all the options, as well as `number` for when it is unspecified. In this case: `"A" | "B" | "C" | number`

### Any
`Any` is supported, though these docs are not ready yet.

### Bytes in JSON
A `bytes` field is a `buffer` in Luau and base64 in JSON, as per Protobuf's rules. The generated `proto` module encodes and decodes it with a base64 written in Luau. That runs anywhere, but it is slow on large fields. On a host with a native base64, you can pass that in instead:
```luau
local proto = require("./LuauProtos/proto")

-- nativeBase64 stands for whatever your host provides.
proto.json.setBufferCodec(function(input: buffer): string
	return nativeBase64.encode(input)
end, function(input: string): buffer
	return nativeBase64.decode(input)
end)
```
- `proto.json.setBufferCodec(serialize: proto.BufferSerializer?, deserialize: proto.BufferDeserializer?)`
	- `serialize` is `(input: buffer) -> string`. `jsonEncode` calls it for every `bytes` field.
	- `deserialize` is `(input: string) -> buffer`. `jsonDecode` calls it for every `bytes` field.
	- Passing `nil` for either goes back to the built-in base64 for it.
	- To keep the JSON the same, `serialize` has to return standard base64 with padding.
	- The `proto` module keeps the functions, and every Luau VM that requires the generated files has its own copy of it. Call this in each one before a message with `bytes` fields is JSON encoded or decoded there. It can be called after the generated files are required.
	- `google.protobuf.BytesValue` is not affected. Its JSON is currently the bytes as they are, not base64.
