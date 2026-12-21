package core;

import haxe.io.Bytes;
import haxe.io.BytesOutput;
import haxe.io.BytesInput;

typedef DebugLocation = {
    var pc:Int;
    var file:String;
    var line:Int;
    var functionName:String;
    var slots:Array<{name:String,slot:Int}>;
}

class ByteCode {
    public static inline var MAGIC = 0x414243;
    public static inline var VERSION = 2;

    public var instructions:Bytes;

    public var debugLocations:Array<DebugLocation>;

    public function new(instructions:Bytes, ?debugLocations:Array<DebugLocation>) {
        this.instructions = instructions;
        this.debugLocations = debugLocations == null ? [] : debugLocations;
    }

    public function encode():Bytes {
        var out = new BytesOutput();
        out.bigEndian = false;

        out.writeInt24(MAGIC);
        out.writeUInt16(VERSION);
        out.writeInt32(instructions.length);
        out.write(instructions);
        var metadata = Bytes.ofString(haxe.Json.stringify(debugLocations));
        out.writeInt32(metadata.length);
        out.write(metadata);
        
        return out.getBytes();
    }

    public static function decode(data:Bytes):ByteCode {
        var input = new BytesInput(data);
        input.bigEndian = false;

        var magic = input.readInt24();
        if (magic != MAGIC) throw "Invalid Magic Number!";

        var version = input.readUInt16();
        if (version > VERSION) throw "Bytecode version too new!";

        var len = input.readInt32();
        var code = input.read(len);

        var locations:Array<DebugLocation> = [];
        if (version >= 2) {
            var size = input.readInt32();
            if (size < 0 || size > data.length - input.position) throw "Invalid debug metadata length";
            locations = cast haxe.Json.parse(input.read(size).toString());
        }
        return new ByteCode(code, locations);
    }
}
