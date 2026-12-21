package core.jit;

import core.decompile.BytecodeReader.Instruction;
import haxe.ds.IntMap;

// The VM implements the same actual dispatch used by CALL_MEMBER and
// rejects native/dynamic fields. It is called only at a batch boundary.
typedef FusionTarget = {
    var addr:Int;
    var count:Int;
}

typedef FusionResolver = (site:Int, receiver:Dynamic, name:String)->Null<FusionTarget>;

typedef FusionGuard = {
    var site:Int;
    var slot:Int;
    var name:String;
    var addr:Int;
    var count:Int;
}

private typedef FusionValue = {
    var kind:Int; // 0 numeric, 1 boolean, 2 invariant receiver, 3 method name
    var slot:Int;
    var name:String;
}

// Conservative lowering from bytecode into the existing verified numeric
// IR. Calls are replaced with argument stores and a remapped pure leaf body.
// The VM bytecode itself is never rewritten.
class LoopFusion {
    public var start(default,null):Int;
    public var end(default,null):Int;
    public var hits:Int=0;
    public var cooldown:Int=0;
    public var guardStreak:Int=0;
    public var rejected:Int=0;
    public var versions:Int=0;
    var source:Array<Instruction>;
    var callerMax:Int;
    var changed:IntMap<Bool>;

    function new(source:Array<Instruction>,callerMax:Int,changed:IntMap<Bool>) {
        this.source=source;
        this.start=source[0].pc;
        this.end=source[source.length-1].end;
        this.callerMax=callerMax;
        this.changed=changed;
    }

    // Reject IO, native calls, arbitrary branching and object writes before
    // retaining any bytecode. Full symbolic verification follows at hot entry.
    public static function candidate(code:Array<Instruction>,first:Int,last:Int):Null<LoopFusion> {
        if (first<0 || last<=first || last>=code.length || last-first+1>128) return null;
        var calls=0;
        var condition=false;
        var maxSlot=-1;
        var stores=new IntMap<Bool>();
        for (i in first...(last+1)) {
            var ins=code[i];
            switch (ins.op) {
                case "LOAD","STORE":
                    var slot:Int=ins.args[0];
                    if (slot<0 || slot>=256) return null;
                    if (slot>maxSlot) maxSlot=slot;
                    if (ins.op=="STORE") {
                        if (!condition) return null;
                        stores.set(slot,true);
                    }
                case "PUSH_INT","PUSH_FLOAT","PUSH_STRING","ADD","SUB","MUL","DIV",
                    "LT","GT","LE","GE","EQ","NE","DUP","POP":
                    // No additional candidate constraints for these opcodes.
                    {}
                case "JMP_IF_FALSE":
                    if (condition || ins.args[0]!=code[last].end) return null;
                    condition=true;
                case "JMP":
                    if (!condition || i!=last || ins.args[0]!=code[first].pc) return null;
                case "CALL","CALL_ARGS","CALL_MEMBER":
                    if (!condition) return null;
                    calls++;
                    if (calls>8) return null;
                default: return null;
            }
        }
        if (!condition || calls==0 || code[last].op!="JMP") return null;
        return new LoopFusion(code.slice(first,last+1),maxSlot,stores);
    }

    static inline function value(kind:Int,slot:Int=-1,name:String=null):FusionValue
        return {kind:kind,slot:slot,name:name};

    static inline function popKind(stack:Array<FusionValue>,kind:Int):Bool
        return stack.length>0 && stack.pop().kind==kind;

    // Synthetic instructions retain the original call's source PC. They are
    // only passed to NumericPlan/LoopPlan, never dispatched by the VM.
    static inline function emit(out:Array<Instruction>,site:Instruction,op:String,args:Array<Dynamic>):Void
        out.push({pc:site.pc,end:site.end,op:op,args:args});

    static function appendLeaf(out:Array<Instruction>,site:Instruction,leaf:NumericPlan,base:Int):Bool {
        var i=0;
        while (i<leaf.program.length) {
            var op=leaf.program[i++];
            var arg=leaf.program[i++];
            switch (op) {
                case 0x01: emit(out,site,"PUSH_INT",[arg]);
                case 0x12: emit(out,site,"PUSH_FLOAT",[leaf.constants[arg]]);
                case 0x09: emit(out,site,"LOAD",[base+arg]);
                case 0x08: emit(out,site,"STORE",[base+arg]);
                case 0x02: emit(out,site,"ADD",[]);
                case 0x03: emit(out,site,"SUB",[]);
                case 0x04: emit(out,site,"MUL",[]);
                case 0x05: emit(out,site,"DIV",[]);
                case 0x14: emit(out,site,"LT",[]);
                case 0x15: emit(out,site,"GT",[]);
                case 0x16: emit(out,site,"LE",[]);
                case 0x17: emit(out,site,"GE",[]);
                case 0x18: emit(out,site,"EQ",[]);
                case 0x19: emit(out,site,"NE",[]);
                case 0x23: emit(out,site,"DUP",[]);
                case 0x2B: emit(out,site,"POP",[]);
                case 0x0D: return i==leaf.program.length;
                default: return false;
            }
            if (out.length>128) return false;
        }
        return false;
    }

    public function specialize(locals:Array<Dynamic>,leaves:IntMap<NumericPlan>,
        resolver:Null<FusionResolver>):Null<NumericPlan> {
        if (callerMax>=locals.length) return null;
        var stack:Array<FusionValue>=[];
        var out:Array<Instruction>=[];
        var guards:Array<FusionGuard>=[];
        var callAddresses:Array<Int>=[];
        var base=callerMax+1;
        var i=0;
        while (i<source.length) {
            var ins=source[i++];
            switch (ins.op) {
                case "LOAD":
                    var slot:Int=ins.args[0];
                    // The compiler emits LOAD receiver / PUSH_STRING name /
                    // numeric arguments / CALL_MEMBER. Omit only the pair
                    // that is proven to be an invariant local receiver.
                    if (i<source.length && source[i].op=="PUSH_STRING") {
                        if (changed.exists(slot)) return null;
                        var name:String=source[i++].args[0];
                        stack.push(value(2,slot));
                        stack.push(value(3,-1,name));
                    } else {
                        stack.push(value(0)); out.push(ins);
                    }
                case "PUSH_INT","PUSH_FLOAT":
                    stack.push(value(0)); out.push(ins);
                case "ADD","SUB","MUL","DIV","LT","GT","LE","GE","EQ","NE":
                    if (!popKind(stack,0) || !popKind(stack,0)) return null;
                    var comparison=ins.op=="LT" || ins.op=="GT" || ins.op=="LE" ||
                        ins.op=="GE" || ins.op=="EQ" || ins.op=="NE";
                    stack.push(value(comparison?1:0)); out.push(ins);
                case "STORE":
                    if (!popKind(stack,0)) return null;
                    out.push(ins);
                case "DUP":
                    if (stack.length==0 || stack[stack.length-1].kind>1) return null;
                    stack.push(stack[stack.length-1]); out.push(ins);
                case "POP":
                    if (stack.length==0 || stack.pop().kind>1) return null;
                    out.push(ins);
                case "JMP_IF_FALSE":
                    if (stack.length!=1 || !popKind(stack,1)) return null;
                    out.push(ins);
                case "JMP":
                    if (stack.length!=0) return null;
                    out.push(ins);
                case "CALL","CALL_ARGS","CALL_MEMBER":
                    var address:Int=-1;
                    var count:Int=0;
                    var offset:Int=0;
                    var frameSize:Int=0;
                    if (ins.op=="CALL_MEMBER") {
                        count=ins.args[0]; offset=1;
                    } else {
                        address=ins.args[0]; frameSize=ins.args[1];
                        if (ins.op=="CALL_ARGS") {
                            count=ins.args[2]; offset=ins.args[3];
                        }
                    }
                    if (count<0 || count>32 || offset<0 || offset>255) return null;
                    for (_ in 0...count) if (!popKind(stack,0)) return null;
                    if (ins.op=="CALL_MEMBER") {
                        if (stack.length<2 || resolver==null) return null;
                        var method=stack.pop();
                        var receiver=stack.pop();
                        if (method.kind!=3 || receiver.kind!=2 ||
                            receiver.slot>=locals.length || changed.exists(receiver.slot)) return null;
                        var target=resolver(ins.pc,locals[receiver.slot],method.name);
                        if (target==null) return null;
                        address=target.addr; frameSize=target.count;
                        guards.push({site:ins.pc,slot:receiver.slot,name:method.name,addr:address,count:frameSize});
                    }
                    var leaf=leaves.get(address);
                    if (leaf==null || (leaf.mode!=2 && leaf.mode!=3) ||
                        frameSize<offset+count || leaf.maxSlot>=frameSize) return null;
                    // Every initial leaf input must be a supplied numeric
                    // argument. No access to this, captures, uninitialized
                    // frame cells, globals, or fields is allowed.
                    for (input in leaf.inputs) if (input<offset || input>=offset+count) return null;
                    var needed=Std.int(Math.max(offset+count,leaf.maxSlot+1));
                    if (base+needed>256) return null;
                    // Store the arguments in their original evaluation order
                    // (topmost argument first). This scratch range belongs
                    // exclusively to the leaf and is never committed to VM.
                    var n=count;
                    while (n>0) {
                        n--;
                        emit(out,ins,"STORE",[base+offset+n]);
                    }
                    if (!appendLeaf(out,ins,leaf,base)) return null;
                    callAddresses.push(address);
                    stack.push(value(leaf.mode==2?0:1));
                default: return null;
            }
            if (stack.length>32 || out.length>128) return null;
        }
        if (stack.length!=0 || callAddresses.length==0 || out.length==0) return null;
        // The existing Haxe and native verifiers independently validate
        // the expanded stack program, including every scratch slot access.
        var plan=NumericPlan.build(out,0,out.length-1,false);
        if (plan==null || plan.start!=start || plan.end!=end) return null;
        for (input in plan.inputs) if (input>=base) return null;
        plan.configureFusion(callerMax,base,guards,callAddresses);
        plan.integer=LoopPlan.build(out,0,out.length-1,NumericKinds.supportedArithmetic());
        return plan;
    }
}
