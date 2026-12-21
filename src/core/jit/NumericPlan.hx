package core.jit;

import core.decompile.BytecodeReader.Instruction;
import haxe.ds.IntMap;
import core.jit.LoopFusion.FusionGuard;

// A verified numeric region. Loop mode retains the old integer emitter
// when all inputs are Int32. Function modes compile complete leaf bodies
// through RET/RETVAL; no execution of an incomplete function.
class NumericPlan {
    public var start(default,null):Int;
    public var end(default,null):Int;
    public var mode(default,null):Int = 0;
    public var program(default,null):Array<Int> = [];
    public var constants(default,null):Array<Float> = [];
    public var inputs(default,null):Array<Int> = [];
    public var writes(default,null):Array<Int> = [];
    // One iteration's final slot mapping and powers of that mapping.
    // -1 means the value has been computed/canonicalized. A nonnegative
    // index means the original Dynamic box must survive an unchanged copy.
    var copyPowers:Array<Array<Int>>=[];
    var copyWrites:Array<Int>=[];
    var copiedValues:Array<Dynamic>=[];
    public var originalReturnSlot(default,null):Int=-1;
    public var maxSlot(default,null):Int = -1;
    public var frameMaxSlot(default,null):Int = -1;
    public var fusionGuards(default,null):Array<FusionGuard> = [];
    public var fusedAddresses(default,null):Array<Int> = [];
    public var scratch(default,null):Array<Float>;
    public var integer:Null<LoopPlan> = null;
    public var handle:Int = 0;
    public var hits:Int = 0;
    public var cooldown:Int = 0;
    public var guardStreak:Int = 0;
    public var inlineLeaf:Null<InlineLeaf> = null;
    public var profitability:Null<JitProfitability> = null;
    public var output:Array<Float> = [];

    function new(start:Int,end:Int) {
        this.start=start;
        this.end=end;
    }

    public function configureFusion(callerMax:Int,base:Int,guards:Array<FusionGuard>,addresses:Array<Int>):Void {
        frameMaxSlot=callerMax;
        // Scratch-only callee locals never escape into the caller frame.
        writes=[for (slot in writes) if (slot<base) slot];
        fusionGuards=guards;
        fusedAddresses=addresses;
        // Fused argument/local scratch is not part of the caller frame.
        // Keep its provenance mapping for internal reads, but never commit
        // a scratch-only write to the real VM frame.
        copyWrites=[for (slot in copyWrites) if (slot<base) slot];
        if (copyWrites.length==0) {
            copyPowers=[]; copiedValues=[];
        }
    }

    // Symbolically follow only box identity, not number values. The native
    // verifier has already checked the straight-line stack/branch shape.
    function analyzeCopies():Bool {
        var origins:Array<Int>=[for (slot in 0...(maxSlot+1)) slot];
        var stack:Array<Int>=[];
        var i=0;
        while (i<program.length) {
            var op=program[i++];
            var arg=program[i++];
            switch (op) {
                case 0x01,0x12:
                    stack.push(-1);
                case 0x09:
                    stack.push(origins[arg]);
                case 0x08:
                    origins[arg]=stack.pop();
                case 0x40:
                    // -2 is a raw heap box. We cannot reproduce its
                    // identity merely from a double in native scratch.
                    stack.pop(); stack.push(-2);
                case 0x41,0x42:
                    // Heap stores require a computed or literal numeric
                    // value, never an unmodified raw local/heap box.
                    var origin=stack.pop(); stack.pop();
                    if (origin!=-1) return false;
                case 0x02,0x03,0x04,0x05,0x14,0x15,0x16,0x17,0x18,0x19:
                    stack.pop(); stack.pop(); stack.push(-1);
                case 0x23:
                    stack.push(stack[stack.length-1]);
                case 0x2B,0x11:
                    stack.pop();
                case 0x0D:
                    var origin=stack.pop();
                    if (mode==2) originalReturnSlot=origin;
                case 0x0A,0x0B:
                    // Verified loop backedge or void return.
                    {}
                default:
                    return false;
            }
        }
        if (mode!=0) return true;
        // A raw heap read may be used for arithmetic/comparison, but
        // cannot survive as an observable unmodified caller local.
        for (slot in writes) if (origins[slot]==-2) return false;
        copyWrites=[for (slot in writes) if (origins[slot]>=0) slot];
        if (copyWrites.length==0) return true;
        copyPowers=[origins];
        // Compose the mapping once per power of two. This avoids
        // re-executing a loop in Haxe just to preserve raw numeric boxes.
        var span=2;
        while (span<=NativeJit.BUDGET) {
            var previous=copyPowers[copyPowers.length-1];
            var next:Array<Int>=[];
            for (slot in 0...origins.length) {
                var origin=previous[slot];
                next.push(origin<0?-1:previous[origin]);
            }
            copyPowers.push(next);
            span*=2;
        }
        copiedValues=[for (_ in 0...origins.length) null];
        return true;
    }

    // The value of slot after count complete iterations either originated
    // in the frame before the batch or was computed inside the batch.
    // Composition handles cycles, swaps, prefix/postfix temporaries, and
    // a final batch shorter than the regular native budget.
    public function copySource(slot:Int,count:Int):Int {
        if (copyPowers.length==0 || slot<0 || slot>maxSlot ||
            count<=0 || count>NativeJit.BUDGET) return -1;
        var source=slot;
        var power=0;
        while (count>0 && source>=0) {
            if ((count&1)!=0) source=copyPowers[power][source];
            count=count>>1;
            power++;
        }
        return source;
    }

    // Capture before committing anything: a raw copy may refer to a slot
    // being overwritten by another native result. Only finite numeric
    // inputs have passed prepare(), so null safely denotes no raw copy.
    public function captureCopies(locals:Array<Dynamic>,count:Int):Void {
        for (slot in copyWrites) {
            var source=copySource(slot,count);
            copiedValues[slot]=source>=0?locals[source]:null;
        }
    }

    public inline function copiedValue(slot:Int):Dynamic
        return copiedValues.length==0?null:copiedValues[slot];

    public function clearCopies():Void {
        for (slot in copyWrites) copiedValues[slot]=null;
    }

    public static function functionPlan(code:Array<Instruction>,first:Int):Null<NumericPlan> {
        if (first < 0 || first >= code.length) return null;
        var last=first;
        while (last<code.length && last-first<128) {
            var op=code[last].op;
            if (op=="RET" || op=="RETVAL") return build(code,first,last,true);
            if (op=="JMP" || op=="JMP_IF_FALSE") return null;
            last++;
        }
        return null;
    }

    public static function build(code:Array<Instruction>,first:Int,last:Int,isFunction:Bool,memoryRegions:Int=0):Null<NumericPlan> {
        if (first<0 || last<first || last>=code.length || last-first+1>128 ||
            memoryRegions<0 || memoryRegions>NativeJit.MEMORY_REGIONS ||
            (isFunction && memoryRegions>0)) return null;
        var plan=new NumericPlan(code[first].pc,code[last].end);
        var defined=new IntMap<Bool>();
        var needed=new IntMap<Bool>();
        // 0=number, 1=boolean. Bool values may be returned or consumed as
        // a loop condition but are never treated as numeric local values.
        var stack:Array<Int>=[];
        var condition=false;
        var terminal=false;
        var useful=false;
        for (i in first...(last+1)) {
            var ins=code[i];
            var op=-1;
            var arg=0;
            switch (ins.op) {
                case "PUSH_INT":
                    op=0x01; arg=ins.args[0]; stack.push(0);
                case "PUSH_FLOAT":
                    var n:Float=ins.args[0];
                    if (!Math.isFinite(n) || NumericKinds.negativeZero(n)) return null;
                    op=0x12; arg=plan.constants.length; plan.constants.push(n); stack.push(0);
                case "LOAD":
                    op=0x09; arg=ins.args[0];
                    if (arg<0 || arg>=256) return null;
                    if (arg>plan.maxSlot) plan.maxSlot=arg;
                    if (!defined.exists(arg) && !needed.exists(arg)) {
                        needed.set(arg,true); plan.inputs.push(arg);
                    }
                    stack.push(0);
                case "STORE":
                    op=0x08; arg=ins.args[0];
                    if ((!isFunction && !condition) || arg<0 || arg>=256 ||
                        stack.length==0 || stack.pop()!=0) return null;
                    if (arg>plan.maxSlot) plan.maxSlot=arg;
                    if (!defined.exists(arg)) { defined.set(arg,true); plan.writes.push(arg); }
                case "MEMORY_GET":
                    op=0x40; arg=ins.args[0];
                    if (!condition || arg<0 || arg>=memoryRegions ||
                        stack.length==0 || stack.pop()!=0) return null;
                    stack.push(0);
                case "MEMORY_SET","MEMORY_SET_ARRAY":
                    op=ins.op=="MEMORY_SET_ARRAY"?0x42:0x41; arg=ins.args[0];
                    if (!condition || arg<0 || arg>=memoryRegions ||
                        stack.length<2 || stack.pop()!=0 || stack.pop()!=0) return null;
                case "ADD","SUB","MUL","DIV":
                    op=switch (ins.op) {
                        case "ADD": 0x02;
                        case "SUB": 0x03;
                        case "MUL": 0x04;
                        default: 0x05;
                    };
                    if (stack.length<2 || stack.pop()!=0 || stack.pop()!=0) return null;
                    stack.push(0); useful=true;
                case "LT","GT","LE","GE","EQ","NE":
                    op=switch (ins.op) {
                        case "LT": 0x14;
                        case "GT": 0x15;
                        case "LE": 0x16;
                        case "GE": 0x17;
                        case "EQ": 0x18;
                        default: 0x19;
                    };
                    if (stack.length<2 || stack.pop()!=0 || stack.pop()!=0) return null;
                    stack.push(1); useful=true;
                case "DUP":
                    op=0x23;
                    if (stack.length==0) return null;
                    stack.push(stack[stack.length-1]);
                case "POP":
                    op=0x2B;
                    if (stack.length==0) return null;
                    stack.pop();
                case "JMP_IF_FALSE":
                    op=0x11;
                    if (isFunction || condition || ins.args[0]!=plan.end ||
                        stack.length!=1 || stack.pop()!=1) return null;
                    condition=true;
                case "JMP":
                    op=0x0A;
                    if (isFunction || i!=last || ins.args[0]!=plan.start ||
                        !condition || stack.length!=0) return null;
                    terminal=true;
                case "RET":
                    op=0x0B;
                    if (!isFunction || i!=last || stack.length!=0) return null;
                    plan.mode=1; terminal=true;
                case "RETVAL":
                    op=0x0D;
                    if (!isFunction || i!=last || stack.length!=1) return null;
                    plan.mode=stack.pop()==0 ? 2 : 3; terminal=true;
                default: return null;
            }
            if (stack.length>32) return null;
            plan.program.push(op); plan.program.push(arg);
        }
        // Avoid JITting trivial empty/identity functions; bridge overhead
        // would exceed their interpreter cost.
        if (!terminal || (isFunction && !useful)) return null;
        plan.frameMaxSlot=plan.maxSlot;
        if (!plan.analyzeCopies()) return null;
        plan.scratch=[for (_ in 0...(plan.maxSlot+1)) 0.0];
        return plan;
    }
}
