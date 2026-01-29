package core;

import haxe.io.Bytes;
import haxe.io.BytesInput;

class VM {
    var stack:Array<Dynamic>;
    var memory:Array<Int>; 
    var pc:Int = 0;
    var code:Bytes;
    var running:Bool = false;
    var callStack:Array<Int> = [];

    public function new() {
        stack = [];
        memory = [for (i in 0...256) 0]; 
    }

    public function runFromSelf() {
        var selfPath = Sys.programPath();
        if (!sys.FileSystem.exists(selfPath)) return;

        var size = sys.FileSystem.stat(selfPath).size;
        if (size < 8) return;

        var input = sys.io.File.read(selfPath, true);
        try {
            input.seek(size - 4, SeekBegin);
            var bcLength = input.readInt32();

            if (bcLength > 0 && bcLength < 10000000) {
                input.seek(size - 4 - bcLength, SeekBegin);
                var bcBytes = input.read(bcLength);
                input.close();

                var bc = ByteCode.decode(bcBytes);
                this.run(bc);
                Sys.exit(0);
            } else {
                input.close();
            }
        } catch(e:Dynamic) {
            input.close();
        }
    }

    public function run(bc:ByteCode) {
        this.code = bc.instructions;
        this.pc = 0;
        this.running = true;
        this.stack = [];

        while (running && pc < code.length) {
            var op = code.get(pc);
            pc++;

            switch (op) {
                case 0x00: running = false;
                case 0x01:
                    stack.push(code.getInt32(pc));
                    pc += 4;
                case 0x02:
                    stack.push(stack.pop() + stack.pop());
                case 0x04:
                    if (stack.length > 0)
                        Sys.println(stack.pop());
                case 0x05:
                    var addr = code.getInt32(pc);
                    pc += 4;
                    callStack.push(pc);
                    pc = addr;
                case 0x06:
                    var addr = code.get(pc++);
                    memory[addr] = stack.pop();
                case 0x07:
                    var addr = code.get(pc++);
                    stack.push(memory[addr]);
                case 0x08:
                    var addr = code.getInt32(pc);
                    pc = addr;
                case 0x09:
                    if (callStack.length == 0) running = false;
                    else pc = callStack.pop();
                case 0x0A:
                    var len = code.getInt32(pc);
                    pc += 4;
                    var strBytes = code.sub(pc, len);
                    pc += len;
                    stack.push(strBytes.toString());
                case 0x0B:
                    var retVal:Dynamic = null;
                    if (stack.length > 0) retVal = stack.pop();
                    if (callStack.length == 0) running = false;
                    else pc = callStack.pop();
                    if (retVal != null) stack.push(retVal);
                default: 
            }
        }
    }
}
