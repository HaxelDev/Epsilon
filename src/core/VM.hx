package core;

import haxe.io.Bytes;
import sys.io.File;
import sys.FileSystem;

class VM {
    var stack:Array<Dynamic> = [];
    var frames:Array<Frame> = [];
    var globals:Map<String, Dynamic> = new Map();

    var pc:Int = 0;
    var code:Bytes;
    var codeLength:Int = 0;
    var running:Bool = false;

    public function new() {}

    inline function currentFrame():Frame {
        return frames[frames.length - 1];
    }

    public function runFromSelf() {
        var path = Sys.programPath();
        if (!FileSystem.exists(path)) return;

        var size = FileSystem.stat(path).size;
        if (size < 4) return;

        var f = File.read(path, true);
        f.seek(size - 4, SeekBegin);
        var bcSize = f.readInt32();

        if (bcSize <= 0 || bcSize > size) {
            f.close();
            return;
        }

        f.seek(size - 4 - bcSize, SeekBegin);
        var bcBytes = f.read(bcSize);
        f.close();

        var bc = ByteCode.decode(bcBytes);
        run(bc);
        Sys.exit(0);
    }

    public function run(bc:ByteCode) {
        code = bc.instructions;
        codeLength = code.length;
        pc = 0;
        running = true;
        stack = [];
        frames = [];

        frames.push(new Frame(-1, 256));

        while (running && pc < codeLength) {
            var op:OpCode = cast code.get(pc++);
            switch (op) {
                case HALT:
                    running = false;
                case PUSH_INT:
                    stack.push(code.getInt32(pc));
                    pc += 4;
                case PUSH_FLOAT:
                    stack.push(code.getDouble(pc));
                    pc += 8;
                case PUSH_BOOL:
                    stack.push(code.get(pc++) != 0);
                case PUSH_STRING:
                    var len = code.getInt32(pc);
                    pc += 4;
                    var s = code.sub(pc, len).toString();
                    pc += len;
                    stack.push(s);
                case ADD:
                    var b = stack.pop();
                    var a = stack.pop();
                    stack.push(a + b);
                case SUB:
                    var b = stack.pop();
                    var a = stack.pop();
                    stack.push(a - b);
                case MUL:
                    var b = stack.pop();
                    var a = stack.pop();
                    stack.push(a * b);
                case DIV:
                    var b = stack.pop();
                    var a = stack.pop();
                    stack.push(a / b);
                case LT:
                    var right = stack.pop();
                    var left = stack.pop();
                    stack.push(left < right);
                case GT:
                    var right = stack.pop();
                    var left = stack.pop();
                    stack.push(left > right);
                case LE:
                    var right = stack.pop();
                    var left = stack.pop();
                    stack.push(left <= right);
                case GE:
                    var right = stack.pop();
                    var left = stack.pop();
                    stack.push(left >= right);
                case EQ:
                    var right = stack.pop();
                    var left = stack.pop();
                    stack.push(left == right);
                case NE:
                    var right = stack.pop();
                    var left = stack.pop();
                    stack.push(left != right);
                case PRINT:
                    var val = stack.pop();
                    Sys.println(val);
                case STORE:
                    var slot = code.get(pc++);
                    frames[frames.length - 1].locals[slot] = stack.pop();
                case LOAD:
                    var slot = code.get(pc++);
                    stack.push(frames[frames.length - 1].locals[slot]);
                case LOAD_GLOBAL:
                    var len = code.getInt32(pc);
                    pc += 4;
                    var key = code.sub(pc, len).toString();
                    pc += len;
                    stack.push(globals.get(key));
                case STORE_GLOBAL:
                    var len = code.getInt32(pc);
                    pc += 4;
                    var key = code.sub(pc, len).toString();
                    pc += len;
                    globals.set(key, stack.pop());
                case CALL:
                    var addr = code.getInt32(pc);
                    pc += 4;

                    var localsCount = code.get(pc++);

                    frames.push(new Frame(pc, localsCount));
                    pc = addr;
                case CALL_ARGS:
                    var addr = code.getInt32(pc);
                    pc += 4;

                    var localsCount = code.get(pc++);
                    var argCount = code.get(pc++);

                    var newFrame = new Frame(0, localsCount);
                    for (i in 0...argCount) {
                        newFrame.locals[localsCount - argCount + i] = stack.pop();
                    }

                    frames.push(newFrame);
                    frames[frames.length - 1].returnPC = pc;
                    pc = addr;
                case JMP:
                    var addr = code.getInt32(pc);
                    pc = addr;
                case JMP_IF_FALSE:
                    var addr = code.getInt32(pc);
                    pc += 4;
                    var condition = stack.pop();
                    if (!condition) pc = addr;
                case RET:
                    var frame = frames.pop();
                    if (frames.length == 0) {
                        running = false;
                    } else {
                        pc = frame.returnPC;
                    }
                case RETVAL:
                    var value = stack.pop();
                    var frame = frames.pop();
                    pc = frame.returnPC;
                    stack.push(value);
                case CALL_MEMBER:
                    var argCount = code.get(pc++);
                    var args = [];
                    for (i in 0...argCount) {
                        args.unshift(stack.pop());
                    }
                    var methodName = stack.pop();
                    var obj = stack.pop();
                    var method = Reflect.field(obj, methodName);

                    var result = Reflect.callMethod(obj, method, args);
                    stack.push(result);
            }
        }
    }
}
