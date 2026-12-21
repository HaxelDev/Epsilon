package core;

import haxe.ds.IntMap;
import haxe.ds.StringMap;

// A typed row is rooted by an ordered array for the entire run. The map
// contains only its integer index, and reporting never iterates map values.
private class ProfileRow {
    public var address:Int;
    public var name:String;
    public var calls:Float=0;
    public var inclusiveMs:Float=0;
    public var selfMs:Float=0;
    public var interpretedInstructions:Float=0;
    public var nativeJitReturns:Float=0;
    public var inlineReturns:Float=0;
    public var fusedReturns:Float=0;

    public function new(address:Int,name:String) {
        this.address=address;
        this.name=name;
    }

    // Explicit anonymous snapshot keeps JSON output portable across targets.
    public function snapshot():Dynamic {
        return {address:address,name:name,calls:calls,inclusiveMs:inclusiveMs,
            selfMs:selfMs,interpretedInstructions:interpretedInstructions,
            nativeJitReturns:nativeJitReturns,inlineReturns:inlineReturns,fusedReturns:fusedReturns};
    }
}

private typedef NativeRow = {
    var name:String;
    var calls:Float;
    var elapsedMs:Float;
}

class RuntimeProfiler {
    var rows:Array<ProfileRow>=[];
    var rowIndices=new IntMap<Int>();
    var names=new IntMap<String>();
    var nativeRows=new StringMap<NativeRow>();
    var nativeOrder:Array<NativeRow>=[];
    // Reusable activation storage indexed by depth. No per-call anonymous
    // profile frame allocations, and logical inlined calls need no entry.
    var activeIndices:Array<Int>=[];
    var activeStart:Array<Float>=[];
    var activeChild:Array<Float>=[];
    var depth:Int=0;
    var memory:RuntimeMemory;
    var started:Float;
    var instructions:Float=0;
    var sampleCountdown:Int=1024;
    var finished:Bool=false;

    public function new(memory:RuntimeMemory) {
        this.memory=memory;
        started=haxe.Timer.stamp();
        memory.sample();
    }

    public function name(address:Int,label:String):Void {
        if (address<0 || label.length==0) return;
        names.set(address,label);
        if (rowIndices.exists(address)) {
            var index:Int=rowIndices.get(address);
            rows[index].name=label;
        }
    }

    public inline function hasName(address:Int):Bool return names.exists(address);

    public function nameIfAbsent(address:Int,label:String):Void {
        if (!names.exists(address)) name(address,label);
    }

    inline function rowIndex(address:Int):Int {
        if (rowIndices.exists(address)) return cast rowIndices.get(address);
        return addRow(address);
    }

    function addRow(address:Int):Int {
        var label=names.get(address);
        if (label==null) label=address<0 ? "<bootstrap>" : "pc:"+address;
        var index=rows.length;
        rows.push(new ProfileRow(address,label));
        rowIndices.set(address,index);
        return index;
    }

    public function enter(address:Int):Void {
        var i=rowIndex(address);
        rows[i].calls++;
        activeIndices[depth]=i;
        activeStart[depth]=haxe.Timer.stamp();
        activeChild[depth]=0.0;
        depth++;
    }

    public inline function tick(stack:Int,frames:Int):Void {
        instructions++;
        if (depth>0) rows[activeIndices[depth-1]].interpretedInstructions++;
        memory.observeStack(stack,frames);
        if (--sampleCountdown==0) {
            memory.sample();
            sampleCountdown=1024;
        }
    }

    public function leave(jitted:Bool):Void {
        if (depth==0) return;
        depth--;
        var row=rows[activeIndices[depth]];
        var elapsed=Math.max(0,(haxe.Timer.stamp()-activeStart[depth])*1000.0);
        row.inclusiveMs+=elapsed;
        row.selfMs+=Math.max(0,elapsed-activeChild[depth]);
        if (jitted) row.nativeJitReturns++;
        if (depth>0) activeChild[depth-1]+=elapsed;
    }

    public function inlineReturn(address:Int,elapsed:Float):Void {
        var row=rows[rowIndex(address)];
        elapsed=Math.max(0,elapsed);
        row.calls++;
        row.inlineReturns++;
        row.inclusiveMs+=elapsed;
        row.selfMs+=elapsed;
        if (depth>0) activeChild[depth-1]+=elapsed;
    }

    // Machine-code batches do not expose per-leaf timing. Count logical
    // returns but keep the fused execution time in the containing frame.
    public function fusedReturn(address:Int,count:Int):Void {
        var row=rows[rowIndex(address)];
        row.calls+=count;
        row.fusedReturns+=count;
    }

    public function nativeCall(label:String,ms:Float):Void {
        var row=nativeRows.get(label);
        if (row==null) {
            row={name:label,calls:0,elapsedMs:0};
            nativeRows.set(label,row);
            nativeOrder.push(row);
        }
        row.calls++;
        row.elapsedMs+=ms;
    }

    public function finish(memoryReport:Dynamic,jit:Dynamic,failed:Bool,output:String):Dynamic {
        if (finished) return null;
        finished=true;
        while (depth>0) leave(false);
        var elapsed=(haxe.Timer.stamp()-started)*1000.0;

        // Snapshot all stable rows, including native/inline-only functions.
        // Sort an independent array, never the address-indexed backing store.
        var sorted=rows.copy();
        sorted.sort(function(a,b) return a.selfMs>b.selfMs ? -1 : (a.selfMs<b.selfMs ? 1 : 0));
        var functions=[for (row in sorted) row.snapshot()];
        var natives=nativeOrder.copy();
        natives.sort(function(a,b) return a.elapsedMs>b.elapsedMs ? -1 : (a.elapsedMs<b.elapsedMs ? 1 : 0));
        var result:Dynamic={version:3,failed:failed,elapsedMs:elapsed,
            interpretedInstructions:instructions,memory:memoryReport,jit:jit,
            functions:functions,nativeCalls:natives};

        log("Runtime profile (wall time, includes instrumentation)");
        log("Elapsed: "+fmt(elapsed)+" ms | VM instructions: "+instructions);
        if (memoryReport.heapAvailable)
            log("GC heap now: "+fmt(memoryReport.usedBytes/1048576.0)+" MiB | sampled peak: "+
                fmt(memoryReport.sampledPeakBytes/1048576.0)+" MiB");
        else log("GC heap metrics unavailable on this target.");
        log("Frames created/reused: "+memoryReport.framesCreated+"/"+memoryReport.framesReused+
            " | peak physical call depth: "+memoryReport.peakFrames);
        log("Function                         Calls      Self ms     Total ms     Native JIT       Inline        Fused");
        var shown=new IntMap<Bool>();
        for (i in 0...Std.int(Math.min(15,sorted.length))) {
            var r=sorted[i];
            printRow(r);
            shown.set(r.address,true);
        }
        // Keep accelerated functions visible even if their measured self
        // time is below the ordinary top-15 cutoff.
        for (r in sorted) if (!shown.exists(r.address) && (r.nativeJitReturns>0 || r.inlineReturns>0 || r.fusedReturns>0))
            printRow(r);
        if (natives.length>0) {
            log("Native/FFI calls (included in function timings):");
            for (i in 0...Std.int(Math.min(10,natives.length))) {
                var r=natives[i];
                log("  "+r.name+" | "+r.calls+" calls | "+fmt(r.elapsedMs)+" ms");
            }
        }
        if (jit!=null) log("JIT: "+jit.compiled+" compiled blocks | "+jit.nativeIterations+
            " native iterations | "+jit.nativeCalls+" native function calls | "+jit.inlineCalls+
            " inlined calls | "+jit.fusedCalls+" fused calls | "+jit.fallbacks+" fallbacks");
        if (jit!=null && jit.fusedCalls>0)
            log("Fused call timings are included in the containing function; only counts are attributed to leaves.");

        if (output!=null && output!="") {
            try {
                sys.io.File.saveContent(output,haxe.Json.stringify(result,null,"  "));
                log("JSON report: "+output);
            } catch (e:Dynamic) log("Cannot save JSON report: "+Std.string(e));
        }
        return result;
    }

    static function printRow(r:ProfileRow):Void {
        log(StringTools.rpad(r.name," ",33)+StringTools.lpad(Std.string(r.calls)," ",8)+
            StringTools.lpad(fmt(r.selfMs)," ",13)+StringTools.lpad(fmt(r.inclusiveMs)," ",13)+
            StringTools.lpad(Std.string(r.nativeJitReturns)," ",15)+
            StringTools.lpad(Std.string(r.inlineReturns)," ",13)+
            StringTools.lpad(Std.string(r.fusedReturns)," ",13));
    }
    static function fmt(n:Float):String {
        return Std.string(Math.abs(n)<21474836.0 ? Math.round(n*100.0)/100.0 : n);
    }
    static function log(s:String):Void {
        try { Sys.stderr().writeString("[PROFILE] "+s+"\n"); }
        catch (_:Dynamic) {}
    }
}
