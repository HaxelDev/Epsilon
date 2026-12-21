package core.jit;

import core.decompile.BytecodeReader.Instruction;
import haxe.ds.IntMap;

// References do not enter native code. These symbolic values describe
// numeric expressions, invariant local references and literal field keys.
private typedef MemValue = {
    var kind:Int; // 0 number, 1 bool, 2 array/object, 3 field name
    var slot:Int; // root reference slot
    var anchor:Int; // -2 unknown, -1 literal, >=0 initial numeric local
    var offset:Int;
    var name:String;
}

private typedef Region = {
    var root:Int;
    var field:String; // null for an array
    var anchor:Int; // -1 constant index, otherwise initial local
    var offset:Int;
}

class MemoryLoop {
    public var start(default,null):Int;
    public var end(default,null):Int;
    public var hits:Int=0;
    public var cooldown:Int=0;
    public var rejected:Int=0;
    public var warmStarted:Float=0.0;
    public var baseline:Float=0.0;
    public var timedBatches:Int=0;
    public var timedIterations:Float=0;
    public var timedSeconds:Float=0;
    public var numeric(default,null):Null<NumericPlan>=null;
    public var arrayReads(default,null):Int=0;
    public var arrayWrites(default,null):Int=0;
    public var fieldReads(default,null):Int=0;
    public var fieldWrites(default,null):Int=0;
    public var layout(default,null):Array<Int>=[];
    public var data(default,null):Array<Float>=[];
    var objects:Array<Dynamic>=[];
    var regions:Array<Region>=[];
    // Field cells are private numeric slots, never VM local slots.
    // Written-region metadata is derived from verified IR, not mutation
    // of an anonymous descriptor after a read has already created it.
    var fieldSlots:Array<Int>=[];
    var writtenRegions:Array<Bool>=[];
    var originalFields:Array<Dynamic>=[];
    var traceFields:Bool=Sys.getEnv("EPSILON_JIT_MEMORY_TRACE")=="1";
    var tracedFields:Int=0;
    var aliases:IntMap<Int>=new IntMap();
    var source:Array<Instruction>;
    var changed:IntMap<Bool>;
    var callerMax:Int;

    function new(source:Array<Instruction>,changed:IntMap<Bool>,callerMax:Int) {
        this.source=source;
        this.changed=changed;
        this.callerMax=callerMax;
        start=source[0].pc;
        end=source[source.length-1].end;
    }

    public inline function regionCount():Int return regions.length;

    // One straight-line loop condition and one backedge. No calls, global
    // writes, object allocation, nested loops, or other side effects.
    public static function candidate(code:Array<Instruction>,first:Int,last:Int):Null<MemoryLoop> {
        if (first<0 || last<=first || last>=code.length || last-first+1>128) return null;
        var condition=false;
        var memoryOps=0;
        var changed=new IntMap<Bool>();
        var maxSlot=-1;
        for (i in first...(last+1)) {
            var ins=code[i];
            switch (ins.op) {
                case "LOAD","STORE":
                    var slot:Int=ins.args[0];
                    if (slot<0 || slot>=256) return null;
                    if (slot>maxSlot) maxSlot=slot;
                    if (ins.op=="STORE") {
                        if (!condition) return null;
                        changed.set(slot,true);
                    }
                case "PUSH_INT","PUSH_FLOAT","PUSH_STRING","ADD","SUB","MUL","DIV",
                    "LT","GT","LE","GE","EQ","NE","DUP","POP":
                    {}
                case "ARRAY_GET","ARRAY_SET","LOAD_FIELD","STORE_FIELD":
                    if (!condition) return null;
                    memoryOps++;
                    if (memoryOps>24) return null;
                case "JMP_IF_FALSE":
                    if (condition || ins.args[0]!=code[last].end) return null;
                    condition=true;
                case "JMP":
                    if (!condition || i!=last || ins.args[0]!=code[first].pc) return null;
                default: return null;
            }
        }
        if (!condition || memoryOps==0 || code[last].op!="JMP") return null;
        return new MemoryLoop(code.slice(first,last+1),changed,maxSlot);
    }

    static inline function val(kind:Int,slot:Int=-1,anchor:Int=-2,offset:Int=0,name:String=null):MemValue
        return {kind:kind,slot:slot,anchor:anchor,offset:offset,name:name};

    static function plainObject(value:Dynamic):Bool {
        return switch (Type.typeof(value)) {
            case TObject: true;
            default: false;
        };
    }

    static inline function isArray(value:Dynamic):Bool return Std.isOfType(value,Array);

    static inline function emit(out:Array<Instruction>,site:Instruction,op:String,args:Array<Dynamic>):Void
        out.push({pc:site.pc,end:site.end,op:op,args:args});

    static function affine(op:String,left:MemValue,right:MemValue):MemValue {
        // Affine index guesses select a snapshot window only. Native
        // code independently checks the actual index on every access.
        if (op=="ADD" && left.anchor==-1 && right.anchor>=0)
            return affine(op,right,left);
        if ((op=="ADD" || op=="SUB") && left.anchor>=-1 && right.anchor==-1) {
            var offset:Float=left.offset+0.0+(op=="ADD"?right.offset:-1.0*right.offset);
            if (NumericKinds.integral(offset)) return val(0,-1,left.anchor,Std.int(offset));
        }
        return val(0);
    }

    function getRegion(root:Int,field:String,index:MemValue):Int {
        if (field==null && index.anchor< -1) return -1;
        var anchor=field==null?index.anchor:-1;
        var offset=field==null?index.offset:0;
        for (i in 0...regions.length) {
            var r=regions[i];
            if (r.root==root && r.field==field && r.anchor==anchor && r.offset==offset) {
                return i;
            }
        }
        if (regions.length>=NativeJit.MEMORY_REGIONS) return -1;
        regions.push({root:root,field:field,anchor:anchor,offset:offset});
        return regions.length-1;
    }

    // Specialization removes only verified reference/string operations and
    // replaces heap accesses with private, bounds-checked memory IR.
    public function specialize(locals:Array<Dynamic>):Bool {
        if (numeric!=null) return true;
        if (callerMax>=locals.length) return false;
        regions=[];
        aliases=new IntMap();
        arrayReads=0; arrayWrites=0; fieldReads=0; fieldWrites=0;
        var stack:Array<MemValue>=[];
        var values=new IntMap<MemValue>();
        var numericSlots=new IntMap<Bool>();
        var out:Array<Instruction>=[];
        for (ins in source) {
            switch (ins.op) {
                case "LOAD":
                    var slot:Int=ins.args[0];
                    if (aliases.exists(slot)) {
                        stack.push(val(2,aliases.get(slot)));
                    } else if (!numericSlots.exists(slot) && !changed.exists(slot) &&
                        (isArray(locals[slot]) || plainObject(locals[slot]))) {
                        stack.push(val(2,slot));
                    } else {
                        // An existing numeric use must never turn into an
                        // omitted reference assignment later in the loop.
                        numericSlots.set(slot,true);
                        var symbolic=values.get(slot);
                        stack.push(symbolic==null?val(0,-1,slot):symbolic);
                        out.push(ins);
                    }
                case "STORE":
                    if (stack.length==0) return false;
                    var slot:Int=ins.args[0];
                    var value=stack.pop();
                    if (value.kind==2) {
                        if (numericSlots.exists(slot)) return false;
                        // Reference copies are compiler operand temporaries.
                        // Reject changing their original invariant root.
                        if (changed.exists(value.slot)) return false;
                        aliases.set(slot,value.slot);
                    } else if (value.kind==0) {
                        if (aliases.exists(slot)) return false;
                        numericSlots.set(slot,true);
                        values.set(slot,value); out.push(ins);
                    } else return false;
                case "PUSH_INT":
                    var n:Int=ins.args[0]; stack.push(val(0,-1,-1,n)); out.push(ins);
                case "PUSH_FLOAT":
                    var n:Float=ins.args[0];
                    stack.push(NumericKinds.integral(n)?val(0,-1,-1,Std.int(n)):val(0));
                    out.push(ins);
                case "PUSH_STRING":
                    if (stack.length==0 || stack[stack.length-1].kind!=2) return false;
                    var name:String=ins.args[0];
                    stack.push(val(3,-1,-2,0,name));
                    // A field is a single-cell region indexed by zero.
                    emit(out,ins,"PUSH_INT",[0]);
                case "ADD","SUB","MUL","DIV","LT","GT","LE","GE","EQ","NE":
                    if (stack.length<2) return false;
                    var right=stack.pop(); var left=stack.pop();
                    if (left.kind!=0 || right.kind!=0) return false;
                    var compare=ins.op=="LT" || ins.op=="GT" || ins.op=="LE" ||
                        ins.op=="GE" || ins.op=="EQ" || ins.op=="NE";
                    stack.push(compare?val(1):affine(ins.op,left,right)); out.push(ins);
                case "DUP":
                    if (stack.length==0) return false;
                    var value=stack[stack.length-1];
                    if (value.kind==3) return false;
                    stack.push(value); if (value.kind!=2) out.push(ins);
                case "POP":
                    if (stack.length==0) return false;
                    var value=stack.pop();
                    if (value.kind==3) return false;
                    if (value.kind!=2) out.push(ins);
                case "ARRAY_GET","ARRAY_SET","LOAD_FIELD","STORE_FIELD":
                    var store=ins.op=="ARRAY_SET" || ins.op=="STORE_FIELD";
                    var field=ins.op=="LOAD_FIELD" || ins.op=="STORE_FIELD";
                    if (stack.length<(store?3:2)) return false;
                    if (store && stack.pop().kind!=0) return false;
                    var index=stack.pop(); var ref=stack.pop();
                    if (ref.kind!=2 || (field?index.kind!=3:index.kind!=0)) return false;
                    if (field && !plainObject(locals[ref.slot])) return false;
                    if (!field && !isArray(locals[ref.slot])) return false;
                    var id=getRegion(ref.slot,field?index.name:null,index);
                    if (id<0) return false;
                    if (field) {
                        if (store) fieldWrites++; else fieldReads++;
                    } else {
                        if (store) arrayWrites++; else arrayReads++;
                    }
                    emit(out,ins,store?(field?"MEMORY_SET":"MEMORY_SET_ARRAY"):"MEMORY_GET",[id]);
                    if (!store) stack.push(val(0));
                    else if (!field) stack.push(ref); // ARRAY_SET returns receiver
                case "JMP_IF_FALSE":
                    if (stack.length!=1 || stack.pop().kind!=1) return false;
                    out.push(ins);
                case "JMP":
                    if (stack.length!=0) return false;
                    out.push(ins);
                default: return false;
            }
            if (stack.length>32 || out.length>128) return false;
        }
        if (stack.length!=0 || regions.length==0 || out.length==0) return false;
        var verified=NumericPlan.build(out,0,out.length-1,false,regions.length);
        if (verified==null || verified.start!=start || verified.end!=end) return false;
        // Every numeric input must still correspond to an actual local.
        for (slot in verified.inputs) if (slot>=locals.length || aliases.exists(slot)) return false;
        if (!lowerFieldSlots(verified)) return false;
        numeric=verified;
        return true;
    }

    // First verify original heap IR (including raw-box provenance) as
    // before. Only then lower single-cell field operations to scratch
    // slots. A field key is represented by a zero on the numeric stack.
    // GET: pop key, load field slot. SET: store value, pop key.
    // No synthetic slot is added to plan.inputs, plan.writes, copy maps,
    // or the actual frame size. Array operations keep the old bounds
    // checks and dirty tracking.
    function lowerFieldSlots(plan:NumericPlan):Bool {
        fieldSlots=[];
        writtenRegions=[for (_ in regions) false];
        var next=plan.scratch.length;
        if (fieldReads+fieldWrites>0 && next<=callerMax) next=callerMax+1;
        for (r in regions) {
            if (r.field==null) fieldSlots.push(-1);
            else {
                if (next>=256) return false;
                fieldSlots.push(next++);
            }
        }
        var lowered:Array<Int>=[];
        var fieldGetOps=0;
        var fieldSetOps=0;
        var arrayGetOps=0;
        var arraySetOps=0;
        var i=0;
        while (i<plan.program.length) {
            var op=plan.program[i++];
            var arg=plan.program[i++];
            if (op==0x40 || op==0x41 || op==0x42) {
                if (arg<0 || arg>=regions.length) return false;
                if (op!=0x40) writtenRegions[arg]=true;
                var cell=fieldSlots[arg];
                if (cell>=0) {
                    if (op==0x40) {
                        fieldGetOps++;
                        lowered.push(0x2B); lowered.push(0);
                        lowered.push(0x09); lowered.push(cell);
                    } else {
                        if (op!=0x41) return false;
                        fieldSetOps++;
                        lowered.push(0x08); lowered.push(cell);
                        lowered.push(0x2B); lowered.push(0);
                    }
                    continue;
                }
                if (op==0x40) arrayGetOps++;
                else if (op==0x42) arraySetOps++;
                else return false;
            }
            lowered.push(op); lowered.push(arg);
        }
        if (lowered.length>256 || fieldGetOps!=fieldReads ||
            fieldSetOps!=fieldWrites || arrayGetOps!=arrayReads ||
            arraySetOps!=arrayWrites) return false;
        plan.program.resize(0);
        for (word in lowered) plan.program.push(word);
        if (next>256) return false;
        while (plan.scratch.length<next) plan.scratch.push(0.0);
        return true;
    }

    // Prepare all type/range/alias guards before native execution. A
    // descriptor is either an existing plain field or a bounded slice of
    // an actual VM array. Dynamic indexing mirrors ARRAY_GET/SET.
    public function prepareMemory(locals:Array<Dynamic>):Bool {
        clearObjects();
        if (callerMax>=locals.length) return false;
        layout.resize(0); data.resize(0);
        originalFields.resize(0);
        for (i in 0...regions.length) {
            var r=regions[i];
            var obj:Dynamic=locals[r.root];
            var base:Int=0; var length:Int=1;
            if (r.field!=null) {
                if (!plainObject(obj) || !Reflect.hasField(obj,r.field)) return false;
            } else {
                if (!isArray(obj)) return false;
                var size:Int=obj.length;
                var start:Float=r.offset;
                if (r.anchor>=0) {
                    var anchor=locals[r.anchor];
                    if (!NumericKinds.nativeNumber(anchor) || !NumericKinds.isInteger(anchor)) return false;
                    start+=NumericKinds.toInt(anchor);
                }
                if (!NumericKinds.integral(start) || start<0 || start>=size) return false;
                base=Std.int(start);
                if (r.anchor>=0 && changed.exists(r.anchor)) length=Std.int(Math.min(NativeJit.MEMORY_WINDOW,size-base));
            }
            // Two overlapping snapshots with a writer cannot be committed
            // independently. Reuse identical descriptors at specialization;
            // otherwise deopt when actual runtime aliases overlap.
            for (j in 0...objects.length) {
                if (objects[j]!=obj || (!writtenRegions[i] && !writtenRegions[j])) continue;
                var other=regions[j];
                if (r.field!=null || other.field!=null) {
                    if (r.field==other.field) return false;
                } else {
                    var otherBase=layout[j*2]; var otherLength=layout[j*2+1];
                    if (base<otherBase+otherLength && otherBase<base+length) return false;
                }
            }
            objects.push(obj); layout.push(base); layout.push(length);
            if (r.field!=null) {
                var value:Dynamic=Reflect.field(obj,r.field);
                if (!NumericKinds.nativeNumber(value)) return false;
                originalFields[i]=value;
                numeric.scratch[fieldSlots[i]]=value;
                // Keep one dummy snapshot cell to preserve descriptor IDs
                // for array operations in mixed loops.
                data.push(value);
            } else for (j in 0...length) {
                var value:Dynamic=obj[base+j];
                if (!NumericKinds.nativeNumber(value)) return false;
                data.push(value);
            }
        }
        return true;
    }

    static inline function sameBox(a:Dynamic,b:Dynamic):Bool {
        return a==b && Type.typeof(a)==Type.typeof(b);
    }

    // Commit field slots before ANY real VM local or array is modified.
    // The verified loop is straight-line, and a positive iteration count
    // means every written field has been assigned at least once.
    public function commitFields(locals:Array<Dynamic>):Bool {
        if (fieldWrites==0) return true;
        var applied:Array<Int>=[];
        var ok=true;
        try {
            for (i in 0...regions.length) {
                var cell=fieldSlots[i];
                if (cell<0 || !writtenRegions[i]) continue;
                var r=regions[i];
                var obj:Dynamic=locals[r.root];
                var number:Float=numeric.scratch[cell];
                if (!Math.isFinite(number) || NumericKinds.negativeZero(number)) {
                    ok=false;
                    break;
                }
                var value:Dynamic=NumericKinds.boxNumber(number);
                // Add before setting in case a setter throws after mutation.
                applied.push(i);
                Reflect.setField(obj,r.field,value);
                var actual:Dynamic=Reflect.field(obj,r.field);
                if (traceFields && tracedFields<8) {
                    Sys.stderr().writeString('[JIT] field pc=$start name=${r.field} old=${originalFields[i]} expected=$value actual=$actual\n');
                    tracedFields++;
                }
                if (!sameBox(actual,value)) {
                    ok=false;
                    break;
                }
            }
        } catch (_:Dynamic) { ok=false; }
        if (ok) return true;
        // A rejected field write must not leave another field's partial
        // changes behind. If the supposedly plain receiver cannot restore
        // its original value, fail explicitly instead of running twice.
        var j=applied.length;
        while (j>0) {
            var i=applied[--j];
            var r=regions[i];
            var obj:Dynamic=locals[r.root];
            var previous=originalFields[i];
            Reflect.setField(obj,r.field,previous);
            if (!sameBox(Reflect.field(obj,r.field),previous))
                throw "JIT field rollback failed at "+r.field;
        }
        return false;
    }

    // Fields have already been committed and checked. Commit only
    // array cells marked dirty by the native backend and reference
    // temporaries. Synthetic field slots never escape to VM locals.
    public function commitMemory(locals:Array<Dynamic>):Void {
        var plan=numeric;
        var offset=0;
        var valuesBase=plan.scratch.length;
        var dirtyBase=valuesBase+data.length;
        for (i in 0...regions.length) {
            var r=regions[i]; var obj=objects[i];
            var base=layout[i*2]; var length=layout[i*2+1];
            if (fieldSlots[i]<0 && writtenRegions[i]) {
                for (j in 0...length) {
                    if (plan.output[dirtyBase+offset+j]!=0.0)
                        obj[base+j]=NumericKinds.boxNumber(plan.output[valuesBase+offset+j]);
                }
            }
            offset+=length;
        }
        for (slot in aliases.keys()) locals[slot]=locals[aliases.get(slot)];
    }

    public function clearObjects():Void {
        objects.resize(0);
        originalFields.resize(0);
    }
}
