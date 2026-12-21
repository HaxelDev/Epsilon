package core.decompile;

import haxe.io.Bytes;
import haxe.io.BytesInput;
import sys.FileSystem;
import sys.io.File;

typedef Instruction = {
    var pc:Int;
    var end:Int;
    var op:String;
    var args:Array<Dynamic>;
}

typedef Program = {
    var version:Int;
    var payload:Bytes;
    var code:Bytes;
    var embedded:Bool;
    var offset:Int;
    var debug:Array<Dynamic>;
    var instructions:Array<Instruction>;
}

class BytecodeReader {
    public static inline var MAGIC = 0x414243;
    public static inline var MAX_SIZE = 256 * 1024 * 1024;

    static function require(ok:Bool, message:String):Void {
        if (!ok) throw message;
    }

    static function hasMagic(data:Bytes, p:Int):Bool {
        return p >= 0 && p <= data.length - 3 &&
            data.get(p) == 0x43 && data.get(p + 1) == 0x42 && data.get(p + 2) == 0x41;
    }

    public static function read(path:String):Program {
        require(FileSystem.exists(path) && !FileSystem.isDirectory(path), "Input file not found: " + path);
        require(FileSystem.stat(path).size <= MAX_SIZE, "Input exceeds 256 MiB limit");
        return parse(File.getBytes(path));
    }

    public static function parse(data:Bytes):Program {
        require(data.length >= 9, "File is too short");
        var offset = 0;
        var length = data.length;
        var embedded = !hasMagic(data, 0);
        if (embedded) {
            require(data.length >= 13, "Missing Epsilon bytecode");
            length = data.getInt32(data.length - 4);
            require(length >= 9 && length <= data.length - 4, "Invalid embedded bytecode size");
            offset = data.length - 4 - length;
            require(hasMagic(data, offset), "No Epsilon bytecode at the executable footer");
        }
        var payload = data.sub(offset, length);
        var input = new BytesInput(payload);
        input.bigEndian = false;
        input.readInt24();
        var version = input.readUInt16();
        require(version == 1 || version == 2, "Unsupported Epsilon bytecode version: " + version);
        var size = input.readInt32();
        require(size >= 0 && size <= payload.length - input.position, "Invalid instruction length");
        var code = input.read(size);
        var debug:Array<Dynamic> = [];
        if (version == 2) {
            require(payload.length - input.position >= 4, "Missing debug metadata length");
            var debugSize = input.readInt32();
            require(debugSize >= 0 && debugSize <= payload.length - input.position, "Invalid debug metadata length");
            var raw:Dynamic = haxe.Json.parse(input.read(debugSize).toString());
            require(Std.isOfType(raw, Array), "Invalid debug metadata: expected array");
            debug = cast raw;
        }
        require(input.position == payload.length, "Unexpected bytes after Epsilon payload");
        return {version:version, payload:payload, code:code, embedded:embedded, offset:offset,
            debug:debug, instructions:decode(code)};
    }

    static function ensure(input:BytesInput, code:Bytes, bytes:Int):Void {
        require(bytes >= 0 && bytes <= code.length - input.position,
            "Truncated instruction at byte " + input.position);
    }

    static function integer(input:BytesInput, code:Bytes):Int {
        ensure(input, code, 4);
        return input.readInt32();
    }

    static function byte(input:BytesInput, code:Bytes):Int {
        ensure(input, code, 1);
        return input.readByte();
    }

    static function stringOperand(input:BytesInput, code:Bytes):String {
        var length = integer(input, code);
        ensure(input, code, length);
        return input.read(length).toString();
    }

    public static function decode(code:Bytes):Array<Instruction> {
        var input = new BytesInput(code);
        input.bigEndian = false;
        var result:Array<Instruction> = [];
        var boundaries = new haxe.ds.IntMap<Bool>();
        while (input.position < code.length) {
            var pc = input.position;
            var id = input.readByte();
            var args:Array<Dynamic> = [];
            // Mirrors core.OpCode and the operand widths in core.VM.
            var op = switch (id) {
                case 0x00: "HALT";
                case 0x01: args.push(integer(input, code)); "PUSH_INT";
                case 0x02: "ADD";
                case 0x03: "SUB";
                case 0x04: "MUL";
                case 0x05: "DIV";
                case 0x06: "PRINT";
                case 0x07:
                    args.push(integer(input, code)); args.push(byte(input, code)); "CALL";
                case 0x08: args.push(byte(input, code)); "STORE";
                case 0x09: args.push(byte(input, code)); "LOAD";
                case 0x0A: args.push(integer(input, code)); "JMP";
                case 0x0B: "RET";
                case 0x0C: args.push(stringOperand(input, code)); "PUSH_STRING";
                case 0x0D: "RETVAL";
                case 0x0E:
                    args.push(integer(input, code));
                    for (i in 0...3) args.push(byte(input, code));
                    "CALL_ARGS";
                case 0x0F: args.push(stringOperand(input, code)); "STORE_GLOBAL";
                case 0x10: args.push(stringOperand(input, code)); "LOAD_GLOBAL";
                case 0x11: args.push(integer(input, code)); "JMP_IF_FALSE";
                case 0x12: ensure(input, code, 8); args.push(input.readDouble()); "PUSH_FLOAT";
                case 0x13: args.push(byte(input, code) != 0); "PUSH_BOOL";
                case 0x14: "LT";
                case 0x15: "GT";
                case 0x16: "LE";
                case 0x17: "GE";
                case 0x18: "EQ";
                case 0x19: "NE";
                case 0x1A: "PUSH_NULL";
                case 0x1B: args.push(byte(input, code)); "CALL_MEMBER";
                case 0x1C: args.push(integer(input, code)); "PUSH_ARRAY";
                case 0x1D: "ARRAY_GET";
                case 0x1E: "ARRAY_SET";
                case 0x1F: "LOAD_FIELD";
                case 0x20: "STORE_FIELD";
                case 0x21: "PUSH_OBJECT";
                case 0x22:
                    args.push(stringOperand(input, code)); args.push(integer(input, code));
                    args.push(byte(input, code)); "STORE_FUNC_INFO";
                case 0x23: "DUP";
                case 0x24: args.push(byte(input, code)); "CALL_NATIVE";
                case 0x25: "AND";
                case 0x26: "OR";
                case 0x27: "XOR";
                case 0x28:
                    args.push(integer(input, code));
                    for (i in 0...3) args.push(byte(input, code));
                    "MAKE_CALLBACK";
                case 0x29: args.push(byte(input, code)); "CALL_CALLBACK";
                case 0x2A: "MOD";
                case 0x2B: "POP";
                case 0x2C: args.push(integer(input, code)); "PUSH_MAP";
                default: throw "Unknown opcode 0x" + StringTools.hex(id, 2) + " at " + pc;
            };
            boundaries.set(pc, true);
            result.push({pc:pc, end:input.position, op:op, args:args});
        }
        for (ins in result) {
            switch (ins.op) {
                case "JMP", "JMP_IF_FALSE", "CALL", "CALL_ARGS", "MAKE_CALLBACK":
                    var target:Int = ins.args[0];
                    var jump = ins.op == "JMP" || ins.op == "JMP_IF_FALSE";
                    require(boundaries.exists(target) || (jump && target == code.length),
                        "Invalid target " + target + " at " + ins.pc);
                case "PUSH_MAP", "PUSH_ARRAY":
                    var count:Int = ins.args[0];
                    require(count >= 0 && count <= code.length, "Invalid collection size at " + ins.pc);
                default:
            }
        }
        return result;
    }
}
