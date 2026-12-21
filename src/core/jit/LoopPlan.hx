package core.jit;

import core.decompile.BytecodeReader.Instruction;
import haxe.ds.IntMap;

// A single-entry loop with a condition and a straight-line integer body.
// The verifier rejects any stack access that would consume the VM's stack.
class LoopPlan {
    public var start(default,null):Int;
    public var end(default,null):Int;
    public var program(default,null):Array<Int>;
    public var inputs(default,null):Array<Int>;
    public var writes(default,null):Array<Int>;
    public var maxSlot(default,null):Int;
    public var hits:Int = 0;
    public var handle:Int = 0;
    public var disabled:Bool = false;
    public var scratch(default,null):Array<Int>;
    public var output:Array<Int> = [];

    function new(start:Int, end:Int) {
        this.start = start;
        this.end = end;
        program = [];
        inputs = [];
        writes = [];
        maxSlot = -1;
        scratch = [for (_ in 0...256) 0];
    }

    public static function build(code:Array<Instruction>, first:Int, last:Int,
        arithmetic:IntMap<Bool>):Null<LoopPlan> {
        if (first < 0 || last <= first || last - first + 1 > 128) return null;
        var start = code[first].pc;
        var end = code[last].end;
        var plan = new LoopPlan(start,end);
        var defined = new IntMap<Bool>();
        var needed = new IntMap<Bool>();
        // 0 = signed int32, 1 = comparison result (boolean).
        var stack:Array<Int> = [];
        var condition = false;
        for (i in first...(last+1)) {
            var ins = code[i];
            var op = -1;
            var arg = 0;
            switch (ins.op) {
                case "PUSH_INT":
                    op = 0x01;
                    arg = ins.args[0];
                    stack.push(0);
                case "LOAD":
                    op = 0x09;
                    arg = ins.args[0];
                    if (arg < 0 || arg >= 256) return null;
                    if (arg > plan.maxSlot) plan.maxSlot = arg;
                    if (!defined.exists(arg) && !needed.exists(arg)) {
                        needed.set(arg,true);
                        plan.inputs.push(arg);
                    }
                    stack.push(0);
                case "STORE":
                    op = 0x08;
                    arg = ins.args[0];
                    if (!condition || arg < 0 || arg >= 256 || stack.length == 0 || stack.pop() != 0) return null;
                    if (arg > plan.maxSlot) plan.maxSlot = arg;
                    if (!defined.exists(arg)) {
                        defined.set(arg,true);
                        plan.writes.push(arg);
                    }
                case "ADD", "SUB", "MUL":
                    op = ins.op == "ADD" ? 0x02 : ins.op == "SUB" ? 0x03 : 0x04;
                    if (!arithmetic.exists(op) || stack.length < 2) return null;
                    if (stack.pop() != 0 || stack.pop() != 0) return null;
                    stack.push(0);
                case "LT", "GT", "LE", "GE", "EQ", "NE":
                    op = switch (ins.op) {
                        case "LT": 0x14;
                        case "GT": 0x15;
                        case "LE": 0x16;
                        case "GE": 0x17;
                        case "EQ": 0x18;
                        default: 0x19;
                    };
                    if (stack.length < 2 || stack.pop() != 0 || stack.pop() != 0) return null;
                    stack.push(1);
                case "DUP":
                    op = 0x23;
                    if (stack.length == 0) return null;
                    stack.push(stack[stack.length-1]);
                case "POP":
                    op = 0x2B;
                    if (stack.length == 0) return null;
                    stack.pop();
                case "JMP_IF_FALSE":
                    op = 0x11;
                    if (condition || ins.args[0] != end || stack.length != 1 || stack.pop() != 1) return null;
                    condition = true;
                case "JMP":
                    op = 0x0A;
                    if (i != last || ins.args[0] != start || !condition || stack.length != 0) return null;
                default:
                    return null;
            }
            if (stack.length > 32) return null;
            plan.program.push(op);
            plan.program.push(arg);
        }
        if (!condition || code[last].op != "JMP") return null;
        return plan;
    }
}
