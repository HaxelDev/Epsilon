package core;

import haxe.io.Bytes;
import haxe.io.BytesOutput;
import haxe.io.BytesInput;

class ByteCode {
    public static inline var MAGIC = 0x414243;
    public static inline var VERSION = 1;

    public var instructions:Bytes;

    public function new(instructions:Bytes) {
        this.instructions = instructions;
    }

    public function encode():Bytes {
        var out = new BytesOutput();
        out.bigEndian = false;

        out.writeInt24(MAGIC);
        out.writeUInt16(VERSION);
        out.writeInt32(instructions.length);
        out.write(instructions);
        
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

        return new ByteCode(code);
    }
}
