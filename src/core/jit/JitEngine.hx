package core.jit;

import haxe.io.Bytes;
import haxe.ds.IntMap;
import core.decompile.BytecodeReader;
import core.jit.LoopFusion.FusionResolver;
import core.jit.LoopFusion.FusionTarget;

typedef JitStats = {
    var candidates:Int;
    var eligible:Int;
    var compiled:Int;
    var batches:Int;
    var nativeIterations:Float;
    var fallbacks:Int;
    var functionCandidates:Int;
    var eligibleFunctions:Int;
    var compiledFunctions:Int;
    var nativeCalls:Float;
    var numericBatches:Int;
    var guardRetries:Int;
    var cooldownSkips:Float;
    var siteTableBytes:Int;
    var inlineCandidates:Int;
    var inlineCalls:Float;
    var inlineGuardFailures:Float;
    var foldedExpressions:Int;
    var costRejected:Int;
    var adaptiveRejected:Int;
    var measuredFunctions:Int;
    var fusionCandidates:Int;
    var fusionSpecialized:Int;
    var fusionRejected:Int;
    var fusionInvalidations:Int;
    var fusedCompiled:Int;
    var fusedBatches:Int;
    var fusedIterations:Float;
    var fusedCalls:Float;
    var memoryCandidates:Int;
    var memoryCompiled:Int;
    var memoryBatches:Int;
    var memoryIterations:Float;
    var memoryRejected:Int;
    var memoryAdaptiveRejected:Int;
    var arrayReads:Float;
    var arrayWrites:Float;
    var fieldReads:Float;
    var fieldWrites:Float;
    var simdBatches:Int;
    var simdIterations:Float;
    var simdSse2Batches:Int;
    var simdAvx2Batches:Int;
    var simdWidth:Int;
}

typedef FunctionResult = {
    var returnsValue:Bool;
    var value:Dynamic;
}

// Automatic hot-region JIT. All generated code operates on transactional
// private numeric scratch state; the VM owns calls, objects and side effects.
class JitEngine {
    public static inline var HOT_THRESHOLD:Int = 64;
    public static inline var FUNCTION_THRESHOLD:Int = 32;
    static inline var MAX_PLANS:Int = 256;
    static inline var MAX_COMPILED:Int = 128;
    static inline var MAX_LEAF_PLANS:Int = 512;
    static inline var MAX_FUSION_VERSIONS:Int = 4;
    static inline var MAX_FUSION_REJECTIONS:Int = 4;
    // Very small leaves not expressible by InlineLeaf are cheaper to leave
    // to the interpreter than compiling/bridging a native function.
    static inline var MIN_NATIVE_FUNCTION_OPS:Int = 10;

    var plans:IntMap<NumericPlan> = new IntMap();
    var functions:IntMap<NumericPlan> = new IntMap();
    var leaves:IntMap<NumericPlan> = new IntMap();
    var fusionSites:IntMap<LoopFusion> = new IntMap();
    var memorySites:IntMap<MemoryLoop> = new IntMap();
    var memoryCandidates:Int=0;
    var memoryCompiled:Int=0;
    var memoryBatches:Int=0;
    var memoryIterations:Float=0;
    var memoryRejected:Int=0;
    var memoryAdaptiveRejected:Int=0;
    var arrayReads:Float=0;
    var arrayWrites:Float=0;
    var fieldReads:Float=0;
    var fieldWrites:Float=0;
    var simdBatches:Int=0;
    var simdIterations:Float=0;
    var simdSse2Batches:Int=0;
    var simdAvx2Batches:Int=0;
    var simdWidth:Int=0;
    var resolveFusion:Null<FusionResolver>;
    var fusionCandidates:Int=0;
    var fusionSpecialized:Int=0;
    var fusionRejected:Int=0;
    var fusionInvalidations:Int=0;
    var fusedCompiled:Int=0;
    var fusedBatches:Int=0;
    var fusedIterations:Float=0;
    var fusedCalls:Float=0;
    public var lastFusedIterations(default,null):Int=0;
    public var lastFusedAddresses(default,null):Array<Int>=[];
    // Two bits per bytecode address: loop/function entry. Fast negative
    // dispatch for ordinary interpreted instructions. Large programs use
    // the existing sparse maps rather than allocating a huge array.
    var hotSites:Null<Bytes> = null;
    var report:Bool;
    var active:Bool = false;
    var compiled:Int = 0;
    var batches:Int = 0;
    var iterations:Float = 0;
    var candidates:Int = 0;
    var eligible:Int = 0;
    var fallback:Int = 0;
    var functionCandidates:Int = 0;
    var eligibleFunctions:Int = 0;
    var compiledFunctions:Int = 0;
    var nativeCalls:Float = 0;
    var numericBatches:Int = 0;
    var guardRetries:Int = 0;
    var cooldownSkips:Float = 0;
    var siteTableBytes:Int = 0;
    var closed:Bool = false;
    var nativeAvailable:Bool=false;
    var adaptiveTiming:Bool;
    var inlineCandidates:Int=0;
    var inlineCalls:Float=0;
    var inlineGuardFailures:Float=0;
    var foldedExpressions:Int=0;
    var costRejected:Int=0;
    var adaptiveRejected:Int=0;
    var measuredFunctions:Int=0;
    // One result per engine: consumed synchronously by VM, never retained
    // by Epsilon code. Avoid allocating a separate result for every call.
    var functionResult:FunctionResult={returnsValue:false,value:null};

    public function new(code:Bytes, report:Bool, adaptiveTiming:Bool=true, resolveFusion:Null<FusionResolver>=null, fusionEnabled:Bool=true, memoryEnabled:Bool=true) {
        memoryEnabled=memoryEnabled && Sys.getEnv("EPSILON_JIT_MEMORY")!="0";
        var simdMode=Sys.getEnv("EPSILON_JIT_SIMD");
        simdWidth=memoryEnabled && simdMode!="0"?NativeJit.simdWidth():0;
        if (simdMode=="sse2" && simdWidth>2) simdWidth=2;
        this.report=report;
        this.adaptiveTiming=adaptiveTiming;
        this.resolveFusion=resolveFusion;
        nativeAvailable=NativeJit.supported();
        if (!nativeAvailable && report) log("Native JIT unavailable; portable inline leaves only.");

        try {
            if (code.length<=16*1024*1024) {
                hotSites=Bytes.alloc((code.length+3)>>2);
                siteTableBytes=hotSites.length;
            }
            var arithmetic=NumericKinds.supportedArithmetic();
            var decoded=BytecodeReader.decode(code);
            var positions=new IntMap<Int>();
            var targets=new IntMap<Bool>();
            var indirectTargets=new IntMap<Bool>();
            for (i in 0...decoded.length) positions.set(decoded[i].pc,i);
            for (i in 0...decoded.length) {
                var ins=decoded[i];
                if (ins.op=="CALL" || ins.op=="CALL_ARGS") {
                    var addr:Int=ins.args[0];
                    targets.set(addr,true);
                }
                // Compiler emits PUSH_INT <entry> / STORE_GLOBAL
                // <Class.method.__addr__> for runtime method lookup.
                // Callback entries are explicit operands. Validate all targets
                // against decoded instruction boundaries before planning.
                if (ins.op=="MAKE_CALLBACK") {
                    var addr:Int=ins.args[0];
                    indirectTargets.set(addr,true);
                } else if (ins.op=="STORE_FUNC_INFO") {
                    var addr:Int=ins.args[1];
                    indirectTargets.set(addr,true);
                } else if (ins.op=="STORE_GLOBAL" && i>0 &&
                    StringTools.endsWith(cast ins.args[0],".__addr__") &&
                    decoded[i-1].op=="PUSH_INT") {
                    var addr:Int=decoded[i-1].args[0];
                    indirectTargets.set(addr,true);
                }
                if (ins.op!="JMP") continue;
                var target:Int=ins.args[0];
                if (target>=ins.pc || !positions.exists(target)) continue;
                candidates++;
                if (!nativeAvailable || eligible+fusionCandidates+memoryCandidates>=MAX_PLANS ||
                    plans.exists(target) || fusionSites.exists(target) || memorySites.exists(target)) continue;
                var first:Int=positions.get(target);
                var plan=NumericPlan.build(decoded,first,i,false);
                if (plan!=null) {
                    plan.integer=LoopPlan.build(decoded,first,i,arithmetic);
                    plans.set(target,plan);
                    mark(target,1);
                    eligible++;
                } else {
                    var fusion=fusionEnabled?LoopFusion.candidate(decoded,first,i):null;
                    if (fusion!=null) {
                        fusionSites.set(target,fusion);
                        mark(target,1);
                        fusionCandidates++;
                    } else if (memoryEnabled) {
                        var memory=MemoryLoop.candidate(decoded,first,i);
                        if (memory!=null) {
                            memorySites.set(target,memory);
                            mark(target,1); memoryCandidates++;
                        }
                    }
                }
            }
            // Prioritize existing direct-call candidates, then extend to
            // indirect entries. No candidate can exceed the old plan budget.
            var entries=[for (addr in targets.keys()) addr];
            for (addr in indirectTargets.keys()) if (!targets.exists(addr)) entries.push(addr);
            var leafCount=0;
            for (addr in entries) {
                functionCandidates++;
                if (leafCount>=MAX_LEAF_PLANS || (fusionCandidates==0 && eligibleFunctions>=MAX_PLANS) ||
                    !positions.exists(addr)) continue;
                var first:Int=positions.get(addr);
                var plan=NumericPlan.functionPlan(decoded,first);
                if (plan!=null) {
                    // Fusion needs verified leaf bodies even when the
                    // standalone function tier considers them too small.
                    if (fusionCandidates>0) leaves.set(addr,plan);
                    leafCount++;
                    if (eligibleFunctions>=MAX_PLANS) continue;
                    plan.inlineLeaf=InlineLeaf.build(plan);
                    if (plan.inlineLeaf!=null) {
                        inlineCandidates++;
                        foldedExpressions+=plan.inlineLeaf.folded;
                    } else {
                        if (!nativeAvailable) continue;
                        if ((plan.program.length>>1)<MIN_NATIVE_FUNCTION_OPS) {
                            costRejected++;
                            continue;
                        }
                        if (adaptiveTiming) plan.profitability=new JitProfitability();
                    }
                    functions.set(addr,plan);
                    mark(addr,2);
                    eligibleFunctions++;
                }
            }
        } catch (_:Dynamic) {
            plans=new IntMap();
            functions=new IntMap();
            leaves=new IntMap(); fusionSites=new IntMap(); fusionCandidates=0;
            memorySites=new IntMap(); memoryCandidates=0;
            hotSites=null; siteTableBytes=0;
            eligible=0; eligibleFunctions=0; inlineCandidates=0; foldedExpressions=0; costRejected=0;
            if (report) log("Bytecode analysis rejected this program; interpreter only.");
        }
        active=eligible>0 || fusionCandidates>0 || memoryCandidates>0;
        if (report) {
            log("integer arithmetic: ADD, SUB, MUL; scalar SSE2: ADD, SUB, MUL, DIV");
            log(simdWidth==4?"SIMD: AVX2-capable, 4 float64 lanes":simdWidth==2?"SIMD: SSE2, 2 float64 lanes":"SIMD: disabled/unavailable");
            log('loops: $candidates candidates, $eligible numeric, $fusionCandidates fusion, $memoryCandidates memory candidates; hot threshold=$HOT_THRESHOLD');
            log('functions: $functionCandidates candidates, $eligibleFunctions eligible; hot threshold=$FUNCTION_THRESHOLD');
            log('inline leaves=$inlineCandidates, folded=$foldedExpressions, costRejected=$costRejected, timingAdaptation=$adaptiveTiming');
        }
    }

    inline function mark(pc:Int,flag:Int):Void {
        if (hotSites!=null) {
            var index=pc>>2;
            var shift=(pc&3)*2;
            hotSites.set(index,hotSites.get(index)|(flag<<shift));
        }
    }

    inline function unmark(pc:Int,flag:Int):Void {
        if (hotSites!=null) {
            var index=pc>>2;
            hotSites.set(index,hotSites.get(index)&~(flag<<((pc&3)*2)));
        }
    }

    inline function marked(pc:Int,flag:Int):Bool {
        return pc>=0 && (pc>>2)<hotSites.length &&
            ((hotSites.get(pc>>2)>>((pc&3)*2))&flag)!=0;
    }

    public inline function hasLoop(pc:Int):Bool {
        return active && (hotSites==null ? (plans.exists(pc) || fusionSites.exists(pc) || memorySites.exists(pc)) :
            marked(pc,1));
    }

    public inline function hasFunction(pc:Int):Bool {
        return hotSites==null ? functions.exists(pc) :
            marked(pc,2);
    }

    // -1 means ready; -2 means frame too small. For a failed input,
    // return its slot so diagnostics can distinguish a type guard from
    // native arithmetic/IEEE guards without inspecting arbitrary objects.
    function prepare(plan:NumericPlan,locals:Array<Dynamic>):Int {
        if (plan.frameMaxSlot>=locals.length) return -2;
        for (slot in plan.inputs) {
            var value=locals[slot];
            if (!NumericKinds.nativeNumber(value)) return slot;
            plan.scratch[slot]=value;
        }
        return -1;
    }

    function inputReason(plan:NumericPlan,locals:Array<Dynamic>,slot:Int):String {
        if (slot<0) return "frame size guard";
        var value=locals[slot];
        var kind=Std.string(Type.typeof(value));
        if (!NumericKinds.isNumber(value))
            return 'non-numeric input slot=$slot type=$kind';
        var n:Float=value;
        if (!Math.isFinite(n)) return 'non-finite input slot=$slot type=$kind';
        if (NumericKinds.negativeZero(n)) return 'negative zero input slot=$slot type=$kind';
        return 'numeric input guard slot=$slot type=$kind value=$n';
    }

    function fuseAtEntry(pc:Int,locals:Array<Dynamic>):Null<NumericPlan> {
        var site=fusionSites.get(pc);
        if (site==null) return null;
        if (site.cooldown>0) {
            site.cooldown--; cooldownSkips++; return null;
        }
        if (site.hits<HOT_THRESHOLD) {
            site.hits++;
            if (site.hits<HOT_THRESHOLD) return null;
        }
        var plan:Null<NumericPlan>=null;
        try { plan=site.specialize(locals,leaves,resolveFusion); }
        catch (_:Dynamic) { plan=null; }
        if (plan==null) {
            fusionRejected++;
            site.rejected++;
            if (site.rejected>=MAX_FUSION_REJECTIONS) {
                fusionSites.remove(pc); unmark(pc,1);
                if (report) log('fusion rejected pc=$pc (verification/dispatch guard)');
            } else site.cooldown=16<<(site.rejected-1);
            return null;
        }
        site.rejected=0;
        site.versions++;
        plan.hits=HOT_THRESHOLD;
        plans.set(pc,plan);
        fusionSpecialized++;
        if (report) log('fused loop pc=$pc -> ${plan.end} (${plan.fusedAddresses.length} call sites)');
        return plan;
    }

    // Re-check the actual resolved method at every batch boundary. No
    // mutable receiver slot or side-effecting operation exists inside a
    // fused region. Therefore one check per batch is sufficient.
    function fusionStillValid(plan:NumericPlan,locals:Array<Dynamic>):Bool {
        if (plan.fusionGuards.length==0) return true;
        if (resolveFusion==null) return false;
        for (g in plan.fusionGuards) {
            if (g.slot<0 || g.slot>=locals.length) return false;
            var target:Null<FusionTarget>=null;
            try { target=resolveFusion(g.site,locals[g.slot],g.name); }
            catch (_:Dynamic) { return false; }
            if (target==null || target.addr!=g.addr || target.count!=g.count) return false;
        }
        return true;
    }

    function invalidateFusion(plan:NumericPlan):Void {
        fusionInvalidations++;
        fallback++;
        releasePlan(plan);
        plans.remove(plan.start);
        var site=fusionSites.get(plan.start);
        if (site==null || site.versions>=MAX_FUSION_VERSIONS) {
            fusionSites.remove(plan.start); unmark(plan.start,1);
        } else site.cooldown=16;
        if (report) log('fusion invalidated pc=${plan.start}; using VM before re-specialization');
    }

    public function tryRun(pc:Int,locals:Array<Dynamic>):Int {
        lastFusedIterations=0;
        var plan=plans.get(pc);
        if (plan==null) {
            var memory=memorySites.get(pc);
            if (memory!=null) return tryMemory(pc,locals,memory);
            plan=fuseAtEntry(pc,locals);
        }
        if (plan==null || cooling(plan)) return -1;
        if (plan.hits<HOT_THRESHOLD) {
            plan.hits++;
            if (plan.hits<HOT_THRESHOLD) return -1;
        }

        if (plan.frameMaxSlot>=locals.length) {
            guard(plan,"frame size guard"); return -1;
        }
        if (!fusionStillValid(plan,locals)) {
            invalidateFusion(plan); return -1;
        }
        // Keep JIT 0.1.1's fast integer path intact.
        var integer=plan.integer;
        var intMode=integer!=null;
        if (intMode) for (slot in plan.inputs) {
            if (!NumericKinds.isInteger(locals[slot]) ||
                !NumericKinds.nativeNumber(locals[slot])) { intMode=false; break; }
            integer.scratch[slot]=NumericKinds.toInt(locals[slot]);
        }
        var status=0;
        if (intMode) {
            if (integer.handle==0) {
                if (compiled>=MAX_COMPILED) { disable(plan,false,"native block limit"); return -1; }
                integer.handle=NativeJit.compile(integer.program);
                if (integer.handle==0) { disable(plan,false,"integer code generation failed"); return -1; }
                compiled++;
                if (plan.fusedAddresses.length>0) fusedCompiled++;
                if (report) log('compiled loop pc=$pc -> ${plan.end} (Int32)');
            }
            status=NativeJit.runInto(integer.handle,integer.scratch,integer.output);
        } else {
            var badSlot=prepare(plan,locals);
            if (badSlot!=-1) {
                guard(plan,report && plan.guardStreak<6 ? inputReason(plan,locals,badSlot) : "numeric input guard");
                return -1;
            }
            if (plan.handle==0) {
                if (compiled>=MAX_COMPILED) { disable(plan,false,"native block limit"); return -1; }
                plan.handle=NativeJit.compileNumeric(plan.program,plan.constants,0);
                if (plan.handle==0) { disable(plan,false,"SSE2 code generation failed"); return -1; }
                compiled++;
                if (plan.fusedAddresses.length>0) fusedCompiled++;
                if (report) log('compiled loop pc=$pc -> ${plan.end} (numeric SSE2)');
            }
            status=NativeJit.runNumericInto(plan.handle,plan.scratch,0,plan.output);
        }
        if (status<=0 || status>NativeJit.BUDGET+2) {
            guard(plan,"numeric guard (overflow/non-finite/negative zero)"); return -1;
        }
        var count:Int=status==1 ? NativeJit.BUDGET : status-2;
        if (count>0) {
            plan.captureCopies(locals,count);
            for (slot in plan.writes) {
                var original=plan.copiedValue(slot);
                if (original!=null) locals[slot]=original;
                else if (intMode) {
                    var value:Int=integer.scratch[slot];
                    locals[slot]=value;
                } else locals[slot]=NumericKinds.boxNumber(plan.scratch[slot]);
            }
            plan.clearCopies();
        }
        plan.guardStreak=0;
        batches++;
        if (!intMode) numericBatches++;
        iterations+=count;
        if (plan.fusedAddresses.length>0) {
            fusedBatches++;
            fusedIterations+=count;
            fusedCalls+=count*1.0*plan.fusedAddresses.length;
            lastFusedAddresses=plan.fusedAddresses;
            lastFusedIterations=count;
        }
        return status==1 ? plan.start : plan.end;
    }

    function tryMemory(pc:Int,locals:Array<Dynamic>,site:MemoryLoop):Int {
        if (site.cooldown>0) {
            site.cooldown--; cooldownSkips++; return -1;
        }
        if (site.hits<HOT_THRESHOLD) {
            site.hits++;
            if (adaptiveTiming && site.hits==16) site.warmStarted=haxe.Timer.stamp();
            if (site.hits<HOT_THRESHOLD) return -1;
            if (adaptiveTiming && site.warmStarted>0.0)
                site.baseline=(haxe.Timer.stamp()-site.warmStarted)/(HOT_THRESHOLD-16);
        }
        if (site.numeric==null) {
            var valid=false;
            try { valid=site.specialize(locals); } catch (_:Dynamic) {}
            if (!valid) {
                memoryRejected++;
                site.rejected++;
                if (site.rejected>=MAX_FUSION_REJECTIONS) {
                    memorySites.remove(pc); unmark(pc,1);
                    if (report) log('memory rejected pc=$pc (unsupported heap access)');
                } else site.cooldown=16<<(site.rejected-1);
                return -1;
            }
        }
        var plan=site.numeric;
        if (cooling(plan)) return -1;
        // Exclude the first, compilation-bearing batch. Measure complete
        // host snapshot + native execution + heap commit, not SSE alone.
        var measuring=adaptiveTiming && site.baseline>0.0 &&
            plan.handle!=0 && site.timedBatches<4;
        var started=measuring?haxe.Timer.stamp():0.0;
        var badSlot=prepare(plan,locals);
        if (badSlot!=-1) {
            guard(plan,report && plan.guardStreak<6 ? inputReason(plan,locals,badSlot) : "numeric input guard");
            return -1;
        }
        var ready=false;
        try { ready=site.prepareMemory(locals); } catch (_:Dynamic) {}
        if (!ready) {
            site.clearObjects();
            guard(plan,"memory type/alias/range/snapshot guard");
            return -1;
        }
        if (plan.handle==0) {
            if (compiled<MAX_COMPILED)
                plan.handle=NativeJit.compileMemory(plan.program,plan.constants,site.regionCount());
            if (plan.handle==0) {
                site.clearObjects();
                memoryRejected++;
                memorySites.remove(pc); unmark(pc,1);
                if (report) log('memory rejected pc=$pc (native block/code generation limit)');
                return -1;
            }
            compiled++; memoryCompiled++;
            if (report) log('compiled memory loop pc=$pc -> ${plan.end} (${site.regionCount()} guarded regions)');
        }
        var status=NativeJit.runMemoryInto(plan.handle,plan.scratch,site.layout,site.data,plan.output,simdWidth);
        if (status<=0 || status>NativeJit.BUDGET+2) {
            site.clearObjects();
            guard(plan,"native memory bounds/index/numeric guard");
            return -1;
        }
        var lanes=Std.int(plan.output.pop());
        var count:Int=status==1?NativeJit.BUDGET:status-2;
        if (count>0) {
            // Validate field writeback BEFORE committing locals/arrays.
            // If it fails, undo the field writes and let the VM execute
            // this exact batch from its original iteration boundary.
            if (!site.commitFields(locals)) {
                site.clearObjects();
                guard(plan,"field writeback guard (rolled back)");
                return -1;
            }
            plan.captureCopies(locals,count);
            for (slot in plan.writes) {
                var original=plan.copiedValue(slot);
                locals[slot]=original!=null?original:NumericKinds.boxNumber(plan.scratch[slot]);
            }
            plan.clearCopies();
            site.commitMemory(locals);
        }
        site.clearObjects();
        plan.guardStreak=0;
        batches++; numericBatches++; iterations+=count;
        memoryBatches++; memoryIterations+=count;
        if (lanes>=2) {
            simdBatches++; simdIterations+=count;
            if (lanes==4) simdAvx2Batches++; else simdSse2Batches++;
        }
        arrayReads+=count*1.0*site.arrayReads;
        arrayWrites+=count*1.0*site.arrayWrites;
        fieldReads+=count*1.0*site.fieldReads;
        fieldWrites+=count*1.0*site.fieldWrites;
        if (measuring && count>=128) {
            site.timedBatches++;
            site.timedIterations+=count;
            site.timedSeconds+=haxe.Timer.stamp()-started;
            if (site.timedBatches==4) {
                var expected=site.baseline*site.timedIterations;
                if (site.timedSeconds>expected*1.25 && site.timedSeconds-expected>0.0001) {
                    memoryAdaptiveRejected++;
                    releasePlan(plan); memorySites.remove(pc); unmark(pc,1);
                    if (report) log('unprofitable memory loop pc=$pc; returning to interpreter');
                }
            }
        }
        return status==1?plan.start:plan.end;
    }

    // Called after the VM has resolved the real target, before acquiring a
    // frame. The inline verifier permits no effects or local writes.
    public function tryInline(pc:Int,stack:Array<Dynamic>,count:Int,offset:Int,
        frameSize:Int,captures:Null<Array<Dynamic>>):Dynamic {
        var plan=functions.get(pc);
        if (plan==null || plan.inlineLeaf==null || cooling(plan)) return null;
        var value=plan.inlineLeaf.evaluate(stack,count,offset,frameSize,captures);
        if (value==null) {
            inlineGuardFailures++;
            guard(plan,"inline operand guard");
            return null;
        }
        plan.guardStreak=0;
        inlineCalls++;
        return value;
    }

    // During the interpreted warmup, sample only the tail of the window.
    public function shouldSampleInterpreter(pc:Int):Bool {
        var plan=functions.get(pc);
        return plan!=null && plan.profitability!=null && plan.hits>=8 &&
            plan.hits<FUNCTION_THRESHOLD &&
            plan.profitability.interpreterSamples<JitProfitability.MAX_BASELINE;
    }

    public function recordInterpreter(pc:Int,seconds:Float):Void {
        var plan=functions.get(pc);
        if (plan!=null && plan.profitability!=null)
            plan.profitability.observeInterpreter(seconds);
    }

    // Only called at real VM call boundaries. Successful native execution
    // returns through exactly the same VM frame/operand-stack convention.
    public function tryFunction(pc:Int,locals:Array<Dynamic>):Null<FunctionResult> {
        var plan=functions.get(pc);
        if (plan==null || plan.inlineLeaf!=null || cooling(plan)) return null;
        if (plan.hits<FUNCTION_THRESHOLD) {
            plan.hits++;
            if (plan.hits<FUNCTION_THRESHOLD) return null;
        }
        var timing=plan.profitability;
        var measuring=plan.handle!=0 && timing!=null &&
            timing.interpreterSamples>=JitProfitability.MIN_BASELINE &&
            timing.nativeSamples<JitProfitability.NATIVE_SAMPLES;
        var started=measuring ? haxe.Timer.stamp() : 0.0;
        var badSlot=prepare(plan,locals);
        if (badSlot!=-1) {
            guard(plan,report && plan.guardStreak<6 ? inputReason(plan,locals,badSlot) : "numeric input guard");
            return null;
        }
        if (plan.handle==0) {
            if (compiled>=MAX_COMPILED) { disable(plan,true,"native block limit"); return null; }
            plan.handle=NativeJit.compileNumeric(plan.program,plan.constants,plan.mode);
            if (plan.handle==0) { disable(plan,true,"function code generation failed"); return null; }
            compiled++; compiledFunctions++;
            if (report) log('compiled function pc=$pc -> ${plan.end} (numeric SSE2)');
        }
        var status=NativeJit.runNumericInto(plan.handle,plan.scratch,plan.mode,plan.output);
        if (status!=3) {
            guard(plan,"function numeric guard"); return null;
        }
        plan.guardStreak=0;
        nativeCalls++;
        var value:Dynamic=null;
        if (plan.mode==2) value=plan.originalReturnSlot>=0?
            locals[plan.originalReturnSlot]:NumericKinds.boxNumber(plan.output[0]);
        else if (plan.mode==3) value=plan.output[0]!=0.0;
        functionResult.returnsValue=plan.mode!=1;
        functionResult.value=value;
        if (measuring) {
            timing.observeNative(haxe.Timer.stamp()-started);
            if (timing.nativeSamples==JitProfitability.NATIVE_SAMPLES) {
                measuredFunctions++;
                if (timing.shouldReject()) {
                    // This call already succeeded, so return its result.
                    // Future invocations remain interpreted for this run.
                    adaptiveRejected++;
                    releasePlan(plan);
                    functions.remove(pc);
                    unmark(pc,2);
                    if (report) log('unprofitable native function pc=$pc; returning to interpreter');
                }
            }
        }
        return functionResult;
    }

    // A type/number guard is not a permanent code generation failure.
    // Keep verified native code and retry after exponentially spaced hits,
    // with an upper bound on the delay. Scratch state is transactional.
    inline function cooling(plan:NumericPlan):Bool {
        if (plan.cooldown<=0) return false;
        plan.cooldown--;
        cooldownSkips++;
        return true;
    }

    function guard(plan:NumericPlan,reason:String):Void {
        fallback++;
        guardRetries++;
        var firstAtDelay=plan.guardStreak<6;
        if (firstAtDelay) plan.guardStreak++;
        plan.cooldown=16<<(plan.guardStreak-1);
        if (report && firstAtDelay) {
            var suffix=plan.guardStreak==6 ? " (further consecutive failures counted in summary)" : "";
            log('guard pc=${plan.start}: $reason; retry in ${plan.cooldown} hits'+suffix);
        }
    }

    function releasePlan(plan:NumericPlan):Void {
        if (plan.handle!=0) {
            NativeJit.release(plan.handle); plan.handle=0;
        }
        if (plan.integer!=null && plan.integer.handle!=0) {
            NativeJit.release(plan.integer.handle); plan.integer.handle=0;
        }
    }

    function disable(plan:NumericPlan,isFunction:Bool,reason:String):Void {
        fallback++;
        releasePlan(plan);
        if (isFunction) functions.remove(plan.start);
        else { plans.remove(plan.start); fusionSites.remove(plan.start); }
        unmark(plan.start,isFunction?2:1);
        if (report) log('fallback pc=${plan.start}: $reason');
    }

    public function statistics():JitStats {
        return {candidates:candidates, eligible:eligible, compiled:compiled,
            batches:batches, nativeIterations:iterations, fallbacks:fallback,
            functionCandidates:functionCandidates, eligibleFunctions:eligibleFunctions,
            compiledFunctions:compiledFunctions, nativeCalls:nativeCalls,
            numericBatches:numericBatches,guardRetries:guardRetries,
            cooldownSkips:cooldownSkips,siteTableBytes:siteTableBytes,
            inlineCandidates:inlineCandidates,inlineCalls:inlineCalls,
            inlineGuardFailures:inlineGuardFailures,foldedExpressions:foldedExpressions,
            costRejected:costRejected,adaptiveRejected:adaptiveRejected,measuredFunctions:measuredFunctions,
            fusionCandidates:fusionCandidates,fusionSpecialized:fusionSpecialized,
            fusionRejected:fusionRejected,fusionInvalidations:fusionInvalidations,
            fusedCompiled:fusedCompiled,fusedBatches:fusedBatches,
            fusedIterations:fusedIterations,fusedCalls:fusedCalls,
            memoryCandidates:memoryCandidates,memoryCompiled:memoryCompiled,memoryBatches:memoryBatches,memoryIterations:memoryIterations,memoryRejected:memoryRejected,memoryAdaptiveRejected:memoryAdaptiveRejected,arrayReads:arrayReads,arrayWrites:arrayWrites,fieldReads:fieldReads,fieldWrites:fieldWrites,
            simdBatches:simdBatches,simdIterations:simdIterations,simdSse2Batches:simdSse2Batches,simdAvx2Batches:simdAvx2Batches,simdWidth:simdWidth};
    }

    public function close():Void {
        if (closed) return;
        closed=true;
        for (plan in plans) releasePlan(plan);
        for (plan in functions) releasePlan(plan);
        for (site in memorySites) {
            if (site.numeric!=null) releasePlan(site.numeric);
            site.clearObjects();
        }
        if (report) {
            log('summary: compiled=$compiled, batches=$batches, nativeIterations=$iterations, fallbacks=$fallback');
            log('numericBatches=$numericBatches, compiledFunctions=$compiledFunctions, nativeCalls=$nativeCalls');
            log('guardRetries=$guardRetries, cooldownSkips=$cooldownSkips, siteTableBytes=$siteTableBytes');
            log('inlineCalls=$inlineCalls, inlineGuardFailures=$inlineGuardFailures, measuredFunctions=$measuredFunctions, adaptiveRejected=$adaptiveRejected');
            log('fusedCompiled=$fusedCompiled, fusedBatches=$fusedBatches, fusedIterations=$fusedIterations, fusedCalls=$fusedCalls');
            log('memoryCompiled=$memoryCompiled, memoryBatches=$memoryBatches, memoryIterations=$memoryIterations, memoryRejected=$memoryRejected, memoryAdaptiveRejected=$memoryAdaptiveRejected');
            log('arrayReads=$arrayReads, arrayWrites=$arrayWrites, fieldReads=$fieldReads, fieldWrites=$fieldWrites');
            log('simdWidth=$simdWidth, simdBatches=$simdBatches, simdIterations=$simdIterations, simdSse2Batches=$simdSse2Batches, simdAvx2Batches=$simdAvx2Batches');
            log('fusionSpecialized=$fusionSpecialized, fusionRejected=$fusionRejected, fusionInvalidations=$fusionInvalidations');
        }
        plans=new IntMap(); functions=new IntMap(); leaves=new IntMap(); fusionSites=new IntMap(); memorySites=new IntMap();
        lastFusedIterations=0; lastFusedAddresses=[]; hotSites=null; active=false;
    }

    static function log(message:String):Void {
        Sys.stderr().writeString("[JIT] " + message + "\n");
    }
}
