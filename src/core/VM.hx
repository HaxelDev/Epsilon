package core;

import haxe.io.Bytes;
import sys.io.File;
import sys.FileSystem;
import haxe.ds.StringMap;
import core.jit.NumericKinds;
import core.jit.LoopFusion.FusionTarget;

using StringTools;

private typedef MemberTarget = {
    var tag:Dynamic;
    var name:String;
    var addr:Int;
    var count:Int;
}

class VM {
    // Called before an instruction at a recorded statement boundary.
    public var onDebugLocation:Null<(location:core.ByteCode.DebugLocation, depth:Int, values:Array<Dynamic>)->Void> = null;
    var stack:Array<Dynamic> = [];
    var frames:Array<Frame> = [];
    var globals:Map<String, Dynamic> = new Map();
    var functionMetadata:Map<String, {addr:Int, localsCount:Int}> = new Map();

    // VM-lifetime caches. Constants are immutable in the bytecode; member
    // targets are invalidated when class metadata in globals changes.
    var literalStrings = new haxe.ds.IntMap<String>();
    var memberSites = new haxe.ds.IntMap<MemberTarget>();
    var memberSitesUsed:Bool = false;

    // Reuse small call frames to avoid GC spikes in per-frame game code.
    // Buckets are bounded and all references are cleared before reuse.
    var framePool = new haxe.ds.IntMap<Array<Frame>>();
    var pooledFrames:Int = 0;
    var pooledSlots:Int = 0;
    static inline var MAX_POOLED_SLOTS:Int = 4096;

    var memory:RuntimeMemory = new RuntimeMemory();
    var profiler:Null<RuntimeProfiler> = null;
    public var profileEnabled:Bool = Sys.getEnv("EPSILON_PROFILE") == "1";
    public var profileOutput:String = Sys.getEnv("EPSILON_PROFILE_JSON");
    public var lastProfile(default,null):Dynamic = null;

    public function memorySnapshot():Dynamic
        return memory.snapshot(pooledFrames,stack.length,frames.length);

    public function collectMemory():Float return memory.collect();

    // These are caches, never live objects, locals or globals.
    public function trimRuntimeCaches():Int {
        var dropped=pooledFrames;
        framePool=new haxe.ds.IntMap();
        pooledFrames=0;
        pooledSlots=0;
        literalStrings=new haxe.ds.IntMap();
        memberSites=new haxe.ds.IntMap();
        memberSitesUsed=false;
        return dropped;
    }

    var reflection:Dynamic = null;
    var reflectiveFrames:haxe.ds.ObjectMap<Frame, Bool> = new haxe.ds.ObjectMap();
    var pc:Int = 0;
    var code:Bytes;
    var codeLength:Int = 0;
    var running:Bool = false;

    // Enabled by default on supported targets. Debug mode remains interpreted.
    public var jitStats:Bool = Sys.getEnv("EPSILON_JIT_STATS") == "1";
    public var jitEnabled:Bool = Sys.getEnv("EPSILON_JIT") != "0";
    // Tests can disable the wall-clock heuristic for deterministic counts.
    public var jitAdaptiveTiming:Bool = Sys.getEnv("EPSILON_JIT_ADAPTIVE") != "0";
    // Compare the previous tier without disabling the whole JIT.
    public var jitFusionEnabled:Bool = Sys.getEnv("EPSILON_JIT_FUSION") != "0";
    public var lastJitStats(default,null):Null<core.jit.JitEngine.JitStats> = null;

    public var nativeMethods:Map<String, (args:Array<Dynamic>) -> Dynamic> = new Map();
    public var externLibs:Map<String, Dynamic> = new Map();

    public function new() {
        this.nativeMethods = new Map();
        this.externLibs = new Map();
        registerDefaultNatives();
    }
    
    public function addNative(name:String, func:(args:Array<Dynamic>) -> Dynamic) {
        nativeMethods.set(name, func);
    }

    private function registerDefaultNatives() {
        core.stdlib.JsonRuntime.register(this);
        core.stdlib.NetworkRuntime.register(this);
        core.stdlib.MapRuntime.register(this);
        core.stdlib.DllRuntime.register(this);
        core.stdlib.InputRuntime.register(this);
        core.stdlib.ConvertRuntime.register(this);
        core.stdlib.MathRuntime.register(this);
        core.stdlib.StringRuntime.register(this);
        core.stdlib.CharRuntime.register(this);
        core.stdlib.MemoryRuntime.register(this);
    }

    inline function currentFrame():Frame {
        return frames[frames.length - 1];
    }

    function readStringOperand():String {
        var offset=pc;
        var length=code.getInt32(offset);
        var value=literalStrings.get(offset);
        if (value==null) {
            value=code.sub(offset+4,length).toString();
            literalStrings.set(offset,value);
        }
        pc=offset+4+length;
        return value;
    }

    function acquireFrame(returnPC:Int, count:Int):Frame {
        var bucket=framePool.get(count);
        if (bucket!=null && bucket.length>0) {
            pooledFrames--;
            pooledSlots-=count;
            memory.framesReused++;
            var frame=bucket.pop();
            frame.returnPC=returnPC;
            frame.jitSampleAddress=-1;
            return frame;
        }
        memory.framesCreated++;
        return new Frame(returnPC,count);
    }

    function releaseFrame(frame:Frame):Void {
        frame.jitSampleAddress=-1;
        var count=frame.locals.length;
        if (count>256 || pooledFrames>=128 || pooledSlots+count>MAX_POOLED_SLOTS) return;
        var bucket=framePool.get(count);
        if (bucket==null) {
            bucket=[];
            framePool.set(count,bucket);
        }
        if (bucket.length>=8) return;
        for (i in 0...count) frame.locals[i]=null;
        frame.returnPC=-1;
        bucket.push(frame);
        pooledFrames++;
        pooledSlots+=count;
    }

    inline function pushFrame(frame:Frame,address:Int):Void {
        frames.push(frame);
        memory.observeStack(stack.length,frames.length);
        if (profiler!=null) profiler.enter(address);
    }

    inline function profileLeave(jitted:Bool):Void {
        if (profiler!=null) profiler.leave(jitted);
    }

    function finishProfile(failed:Bool):Void {
        if (profiler!=null) {
            // Diagnostics must not replace the original program exception.
            try {
                lastProfile=profiler.finish(memorySnapshot(),lastJitStats,failed,profileOutput);
            } catch (e:Dynamic) {
                try { Sys.stderr().writeString("[PROFILE] Reporting error: "+Std.string(e)+"\n"); }
                catch (_:Dynamic) {}
            }
            profiler=null;
        }
    }

    function popArguments(count:Int):Array<Dynamic> {
        var args:Array<Dynamic>=[];
        var i=count;
        while (i>0) {
            i--;
            args[i]=stack.pop();
        }
        return args;
    }

    function resolveMemberTarget(site:Int,obj:Dynamic,name:String):Null<MemberTarget> {
        var tag:Dynamic=Reflect.field(obj,"__tag__");
        if (tag==null) return null;
        var cached=memberSites.get(site);
        if (cached!=null && cached.tag==tag && cached.name==name) return cached;
        var lookupClass:Dynamic=tag;
        while (lookupClass!=null) {
            var key=lookupClass+"."+name;
            var addr=globals.get(key+".__addr__");
            var count=globals.get(key+".__locals__");
            if (addr!=null && count!=null) {
                var target:MemberTarget={tag:tag,name:name,addr:cast addr,count:cast count};
                memberSites.set(site,target);
                memberSitesUsed=true;
                return target;
            }
            lookupClass=globals.get(lookupClass+".__parent__");
        }
        return null;
    }

    // Same precedence and inheritance lookup as CALL_MEMBER. A method
    // provided directly by the object (native/Haxe function) cannot fuse.
    function resolveFusionTarget(site:Int,obj:Dynamic,name:String):Null<FusionTarget> {
        if (obj==null || Reflect.field(obj,name)!=null) return null;
        var target=resolveMemberTarget(site,obj,name);
        if (target==null) return null;
        return {addr:target.addr,count:target.count};
    }

    function handleCallNative(funcName:String, argCount:Int) {
        var args=popArguments(argCount);
        if (StringTools.startsWith(funcName, "std_reflect_")) {
            reflectNative(funcName.substr(12), args);
            return;
        }
        if (externLibs.exists(funcName)) {
            var func = externLibs.get(funcName);
            var result = Reflect.callMethod(null, func, args);
            stack.push(result);
        } else if (nativeMethods.exists(funcName)) {
            var result = nativeMethods.get(funcName)(args);
            stack.push(result);
        } else {
            // Handle extern functions - in interpreter mode, extern functions are not supported
            // In compiled mode, extern functions call actual C++ functions
            Sys.println("Error: Extern function " + funcName + " cannot be called in interpreter mode.");
            stack.push(null);
        }
    }

    function reflectionData():Dynamic {
        if (reflection == null) {
            var raw = globals.get("__epsilon_reflection__");
            if (raw == null) throw "Reflection metadata missing; rebuild the program";
            reflection = haxe.Json.parse(cast raw);
        }
        return reflection;
    }

    function classNameOf(obj:Dynamic):String {
        if (obj == null || !Reflect.isObject(obj) || Std.isOfType(obj, String) || Std.isOfType(obj, Array)) return "";
        var tag:Dynamic = Reflect.field(obj, "__tag__");
        return Std.isOfType(tag, String) && Reflect.hasField(reflectionData(), tag) ? cast tag : "";
    }

    function reflectMember(cls:String, group:String, name:String):Dynamic {
        var seen = new Map<String,Bool>();
        while (cls != null && cls != "" && !seen.exists(cls)) {
            seen.set(cls,true);
            var info = Reflect.field(reflectionData(), cls);
            if (info == null) break;
            var members = Reflect.field(info, group);
            if (Reflect.hasField(members,name)) return {owner:cls, info:Reflect.field(members,name)};
            cls = info.parent;
        }
        return null;
    }

    function reflectNames(cls:String, group:String):Array<String> {
        var names:Array<String> = [];
        var seen = new Map<String,Bool>();
        var visited = new Map<String,Bool>();
        while (cls != null && cls != "" && !visited.exists(cls)) {
            visited.set(cls,true);
            var info = Reflect.field(reflectionData(),cls);
            if (info == null) break;
            var members = Reflect.field(info,group);
            for (name in Reflect.fields(members)) if (!seen.exists(name)) {
                seen.set(name,true);
                if (Reflect.field(members,name).allowed == true) names.push(name);
            }
            cls = info.parent;
        }
        names.sort(Reflect.compare);
        return names;
    }

    function reflectType(v:Dynamic):String {
        if (v == null) return "null";
        if (Std.isOfType(v,Bool)) return "bool";
        if (Std.isOfType(v,Int)) return "int";
        if (Std.isOfType(v,Float)) return "float";
        if (Std.isOfType(v,String)) return "str";
        if (Std.isOfType(v,EpsilonMap)) return "map";
        if (Std.isOfType(v,Array)) return "array";
        var cls = classNameOf(v);
        return cls == "" ? "dyn" : cls;
    }

    function reflectInstance(obj:Dynamic, target:String):Bool {
        var cls = classNameOf(obj);
        var seen = new Map<String,Bool>();
        while (cls != null && cls != "" && !seen.exists(cls)) {
            if (cls == target) return true;
            seen.set(cls,true);
            var info = Reflect.field(reflectionData(),cls);
            cls = info == null ? null : info.parent;
        }
        return false;
    }

    function reflectCompatible(v:Dynamic, t:String):Bool {
        if (t == "dyn") return true;
        if (t == "float") return Std.isOfType(v,Float) || Std.isOfType(v,Int);
        if (t == "int" || t == "bool" || t == "str") return reflectType(v) == t;
        if (StringTools.startsWith(t,"array<")) {
            if (!Std.isOfType(v,Array)) return false;
            var arr:Array<Dynamic> = cast v;
            for (item in arr) if (!reflectCompatible(item,t.substring(6,t.length-1))) return false;
            return true;
        }
        if (t == "array") return Std.isOfType(v,Array);
        return reflectInstance(v,t);
    }

    function reflectInvoke(key:String, obj:Dynamic, args:Array<Dynamic>, constructor:Bool):Void {
        var addr:Dynamic = globals.get(key + ".__addr__");
        var count:Dynamic = globals.get(key + ".__locals__");
        if (addr == null || count == null || addr < 0 || addr >= codeLength || count < args.length+1) throw "Invalid reflective target: " + key;
        var frame = acquireFrame(pc,cast count);
        if (!constructor) frame.locals[0] = obj;
        for (i in 0...args.length) frame.locals[i+1] = args[i];
        reflectiveFrames.set(frame,true);
        pushFrame(frame,cast addr);
        pc = cast addr;
    }

    function reflectNative(name:String, args:Array<Dynamic>):Void {
        var obj = args[0];
        var cls = classNameOf(obj);
        var member = args.length > 1 ? Std.string(args[1]) : "";
        switch (name) {
            case "class_name": stack.push(cls);
            case "type": stack.push(reflectType(obj));
            case "classes":
                var names = Reflect.fields(reflectionData()); names.sort(Reflect.compare); stack.push(names);
            case "fields": stack.push(reflectNames(cls,"fields"));
            case "methods": stack.push(reflectNames(cls,"methods"));
            case "instance": stack.push(reflectInstance(obj,member));
            case "has_field", "has_method":
                var m = reflectMember(cls,name == "has_field" ? "fields" : "methods",member);
                stack.push(m != null && m.info.allowed == true);
            case "get_field", "set_field":
                var m = reflectMember(cls,"fields",member);
                if (m == null || m.info.allowed != true) throw "Reflection: inaccessible field " + member;
                if (name == "get_field") stack.push(Reflect.field(obj,member));
                else {
                    if (!reflectCompatible(args[2],m.info.type)) throw "Reflection: incompatible field type " + member;
                    Reflect.setField(obj,member,args[2]); stack.push(true);
                }
            case "call":
                var m = reflectMember(cls,"methods",member);
                if (m == null || m.info.allowed != true) throw "Reflection: inaccessible method " + member;
                var values:Array<Dynamic> = cast args[2];
                if (values.length != m.info.arity) throw "Reflection: incorrect argument count";
                for (i in 0...values.length) if (!reflectCompatible(values[i],m.info.types[i])) throw "Reflection: incompatible argument type";
                reflectInvoke(m.owner + "." + member,obj,values,false);
            case "create":
                var target = Std.string(obj);
                var info = Reflect.field(reflectionData(),target);
                if (info == null || info.ctor.allowed != true) throw "Reflection: inaccessible constructor " + target;
                var values:Array<Dynamic> = cast args[1];
                if (values.length != info.ctor.arity) throw "Reflection: incorrect constructor argument count";
                for (i in 0...values.length) if (!reflectCompatible(values[i],info.ctor.types[i])) throw "Reflection: incompatible constructor argument type";
                reflectInvoke(target,null,values,true);
            default: throw "Unknown reflection operation: " + name;
        }
    }

    public function runFromSelf() {
        var path = Sys.programPath();
        // On macOS, modifying a signed Mach-O image can invalidate its signature.
        // The builder puts the bytecode beside an unchanged runtime executable.
        if (Sys.systemName() == "Mac") {
            var sidecar = path + ".epsilon.ebc";
            if (FileSystem.exists(sidecar)) {
                if (FileSystem.isDirectory(sidecar)) throw "Invalid bytecode sidecar: " + sidecar;
                run(ByteCode.decode(File.getBytes(sidecar)));
                Sys.exit(0);
                return;
            }
        }
        if (!FileSystem.exists(path)) return;
        var size = FileSystem.stat(path).size;
        if (size < 13) return;
        var f = File.read(path, true);
        f.bigEndian = false;
        f.seek(size - 4, SeekBegin);
        var bcSize = f.readInt32();
        if (bcSize < 9 || bcSize > size - 4) {
            f.close();
            return;
        }
        f.seek(size - 4 - bcSize, SeekBegin);
        if (f.readInt24() != ByteCode.MAGIC) {
            f.close();
            return;
        }
        // The trailer length covers the entire payload, including v2 debug
        // metadata. Decode that payload rather than treating it as code only.
        f.seek(size - 4 - bcSize, SeekBegin);
        var payload = f.read(bcSize);
        f.close();
        run(ByteCode.decode(payload));
        Sys.exit(0);
    }

    // Fast leaf calls read from the operand stack without consuming it
    // until the guards succeed. Call-site dispatch remains authoritative.
    function tryInlineCall(jit:core.jit.JitEngine,address:Int,count:Int,offset:Int,
        localsCount:Int,drop:Int,captures:Null<Array<Dynamic>>):Bool {
        var started=profiler!=null ? haxe.Timer.stamp() : 0.0;
        var result=jit.tryInline(address,stack,count,offset,localsCount,captures);
        if (result==null) return false;
        for (i in 0...(count+drop)) stack.pop();
        stack.push(result);
        if (profiler!=null) profiler.inlineReturn(address,(haxe.Timer.stamp()-started)*1000.0);
        return true;
    }

    inline function finishJitSample(frame:Frame,jit:Null<core.jit.JitEngine>):Void {
        if (jit!=null && frame.jitSampleAddress>=0) {
            jit.recordInterpreter(frame.jitSampleAddress,haxe.Timer.stamp()-frame.jitSampleStart);
            frame.jitSampleAddress=-1;
        }
    }

    function tryNativeFunction(jit:core.jit.JitEngine):Void {
        var frame = currentFrame();
        var result = jit.tryFunction(pc,frame.locals);
        if (result == null) {
            if (jit.shouldSampleInterpreter(pc)) {
                frame.jitSampleAddress=pc;
                frame.jitSampleStart=haxe.Timer.stamp();
            }
            return;
        }
        frames.pop();
        profileLeave(true);
        pc = frame.returnPC;
        releaseFrame(frame);
        if (result.returnsValue) stack.push(result.value);
    }

    public function run(bc:ByteCode) {
        lastJitStats = null;
        lastProfile = null;
        memory=new RuntimeMemory();
        profiler=null;
        code = bc.instructions;
        codeLength = code.length;
        pc = 0;
        running = true;
        stack = [];
        frames = [];
        reflection = null;
        reflectiveFrames = new haxe.ds.ObjectMap();
        globals = new Map();
        functionMetadata = new Map();
        literalStrings = new haxe.ds.IntMap();
        memberSites = new haxe.ds.IntMap();
        memberSitesUsed=false;
        framePool = new haxe.ds.IntMap();
        pooledFrames=0;
        pooledSlots=0;
        if (profileEnabled || (profileOutput!=null && profileOutput!=""))
            profiler=new RuntimeProfiler(memory);

        // A report always includes the bytecode bootstrap.
        pushFrame(acquireFrame(-1,256),-1);

        var debugDir = Sys.getEnv("EPSILON_DEBUG_DIR");
        var debugSession = debugDir == null ? null : new DebugSession(debugDir);
        var traceEnabled = Sys.getEnv("EPSILON_DEBUG_TRACE") == "1";
        var locations = new haxe.ds.IntMap<core.ByteCode.DebugLocation>();
        if (traceEnabled || onDebugLocation != null || debugSession != null)
            for (location in bc.debugLocations) locations.set(location.pc, location);
        if (debugSession != null) debugSession.ready(bc.debugLocations);
        var jit:Null<core.jit.JitEngine> = null;
        if (jitEnabled) {
            if (traceEnabled || onDebugLocation != null || debugSession != null) {
                if (jitStats) Sys.stderr().writeString("[JIT] Disabled during EDB/debug tracing.\n");
            } else {
                jit = new core.jit.JitEngine(code,jitStats,jitAdaptiveTiming && profiler==null,resolveFusionTarget,jitFusionEnabled);
            }
        }
        try {
            while (running && pc < codeLength) {
                if ((traceEnabled || onDebugLocation != null || debugSession != null) && locations.exists(pc)) {
                    var location = locations.get(pc);
                    if (debugSession != null) debugSession.visit(location, frames, locations);
                    if (traceEnabled) Sys.stderr().writeString('[EDB] ${location.file}:${location.line} ${location.functionName} pc=$pc depth=${frames.length}\n');
                    if (onDebugLocation != null) onDebugLocation(location, frames.length, frames[frames.length-1].locals.copy());
                }
                if (jit != null && onDebugLocation == null && jit.hasLoop(pc)) {
                    var nextPC = jit.tryRun(pc,currentFrame().locals);
                    if (nextPC >= 0) {
                        if (profiler!=null && jit.lastFusedIterations>0)
                            for (address in jit.lastFusedAddresses)
                                profiler.fusedReturn(address,jit.lastFusedIterations);
                        pc = nextPC;
                        continue;
                    }
                }
                if (profiler!=null) profiler.tick(stack.length,frames.length);
                var op:OpCode = cast code.get(pc++);
                switch (op) {
                    case HALT:
                        running = false;
                    case PUSH_INT:
                        stack.push(code.getInt32(pc));
                        pc += 4;
                    case PUSH_FLOAT:
                        stack.push(NumericKinds.boxNumber(code.getDouble(pc)));
                        pc += 8;
                    case PUSH_BOOL:
                        stack.push(code.get(pc++) != 0);
                    case PUSH_NULL:
                        stack.push(null);
                    case PUSH_STRING:
                        stack.push(readStringOperand());
                    case ADD:
                        var b = stack.pop();
                        var a = stack.pop();
                        var result = NumericKinds.arithmetic(OpCode.ADD,a,b);
                        if (result != null) stack.push(result);
                        else if (Std.isOfType(a,String) || Std.isOfType(b,String))
                            stack.push(Std.string(a) + Std.string(b));
                        else stack.push(a+b);
                    case SUB:
                        var b = stack.pop();
                        var a = stack.pop();
                        var result = NumericKinds.arithmetic(OpCode.SUB,a,b);
                        if (result != null) stack.push(result);
                        else stack.push(a - b);
                    case MUL:
                        var b = stack.pop();
                        var a = stack.pop();
                        var result = NumericKinds.arithmetic(OpCode.MUL,a,b);
                        if (result != null) stack.push(result);
                        else stack.push(a * b);
                    case DIV:
                        var b = stack.pop();
                        var a = stack.pop();
                        var result = NumericKinds.arithmetic(OpCode.DIV,a,b);
                        if (result != null) stack.push(result);
                        else stack.push(a / b);
                    case MOD:
                        var b = stack.pop();
                        var a = stack.pop();
                        stack.push(a % b);
                    case POP:
                        stack.pop();
                    case LT:
                        var right = stack.pop();
                        var left = stack.pop();
                        var result = NumericKinds.comparison(OpCode.LT,left,right);
                        if (result != null) {
                            var exact:Bool = result;
                            stack.push(exact);
                        } else stack.push(left < right);
                    case GT:
                        var right = stack.pop();
                        var left = stack.pop();
                        var result = NumericKinds.comparison(OpCode.GT,left,right);
                        if (result != null) {
                            var exact:Bool = result;
                            stack.push(exact);
                        } else stack.push(left > right);
                    case LE:
                        var right = stack.pop();
                        var left = stack.pop();
                        var result = NumericKinds.comparison(OpCode.LE,left,right);
                        if (result != null) {
                            var exact:Bool = result;
                            stack.push(exact);
                        } else stack.push(left <= right);
                    case GE:
                        var right = stack.pop();
                        var left = stack.pop();
                        var result = NumericKinds.comparison(OpCode.GE,left,right);
                        if (result != null) {
                            var exact:Bool = result;
                            stack.push(exact);
                        } else stack.push(left >= right);
                    case EQ:
                        var right = stack.pop();
                        var left = stack.pop();
                        var result = NumericKinds.comparison(OpCode.EQ,left,right);
                        if (result != null) {
                            var exact:Bool = result;
                            stack.push(exact);
                        } else stack.push(left == right);
                    case NE:
                        var right = stack.pop();
                        var left = stack.pop();
                        var result = NumericKinds.comparison(OpCode.NE,left,right);
                        if (result != null) {
                            var exact:Bool = result;
                            stack.push(exact);
                        } else stack.push(left != right);
                    case AND:
                        var right = stack.pop();
                        var left = stack.pop();
                        stack.push(left && right);
                    case OR:
                        var right = stack.pop();
                        var left = stack.pop();
                        stack.push(left || right);
                    case XOR:
                        var right = stack.pop();
                        var left = stack.pop();
                        stack.push((left && !right) || (!left && right));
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
                        var key=readStringOperand();
                        stack.push(globals.get(key));
                    case STORE_GLOBAL:
                        var key=readStringOperand();
                        var value=stack.pop();
                        globals.set(key,value);
                        if (profiler!=null && StringTools.endsWith(key,".__addr__") &&
                            Std.isOfType(value,Int)) profiler.name(cast value,key.substr(0,key.length-9));
                        // A method-cache entry is valid only while the
                        // address, local count and inheritance chain match.
                        if (memberSitesUsed && (StringTools.endsWith(key,".__addr__") ||
                            StringTools.endsWith(key,".__locals__") ||
                            StringTools.endsWith(key,".__parent__"))) {
                            memberSites=new haxe.ds.IntMap();
                            memberSitesUsed=false;
                        }
                    case MAKE_CALLBACK:
                        var addr = code.getInt32(pc); pc += 4;
                        var count = code.get(pc++); var captures = code.get(pc++); var arity = code.get(pc++);
                        var values = frames[frames.length-1].locals.slice(0,captures);
                        memory.callbacksCreated++;
                        if (profiler!=null) profiler.nameIfAbsent(addr,"callback@"+addr);
                        stack.push({callback:true, addr:addr, count:count, captures:values, arity:arity});
                    case CALL_CALLBACK:
                        var argc = code.get(pc++);
                        var cb:Dynamic = stack[stack.length-argc-1];
                        if (cb == null || Reflect.field(cb,"callback") != true || argc != cb.arity) throw "Invalid callback invocation";
                        var values:Array<Dynamic> = cb.captures;
                        var callbackAddress:Int=cb.addr;
                        var callbackCount:Int=cb.count;
                        if (jit!=null && jit.hasFunction(callbackAddress) &&
                            tryInlineCall(jit,callbackAddress,argc,values.length,callbackCount,1,values))
                            continue;
                        var frame = acquireFrame(pc,callbackCount);
                        for (i in 0...values.length) frame.locals[i] = values[i];
                        var i=argc;
                        while (i>0) {
                            i--;
                            frame.locals[values.length+i]=stack.pop();
                        }
                        stack.pop();
                        pushFrame(frame,callbackAddress);
                        pc = callbackAddress;
                        if (jit != null && jit.hasFunction(pc)) tryNativeFunction(jit);
                    case CALL:
                        var addr = code.getInt32(pc);
                        pc += 4;

                        var localsCount = code.get(pc++);

                        if (jit!=null && jit.hasFunction(addr) &&
                            tryInlineCall(jit,addr,0,0,localsCount,0,null)) continue;
                        pushFrame(acquireFrame(pc,localsCount),addr);
                        pc = addr;
                        if (jit != null && onDebugLocation == null && jit.hasFunction(pc))
                            tryNativeFunction(jit);
                    case CALL_ARGS:
                        var addr = code.getInt32(pc);
                        pc += 4;

                        var localsCount = code.get(pc++);
                        var argCount = code.get(pc++);
                        var argOffset = code.get(pc++);

                        if (jit!=null && jit.hasFunction(addr) &&
                            tryInlineCall(jit,addr,argCount,argOffset,localsCount,0,null)) continue;
                        var newFrame=acquireFrame(pc,localsCount);
                        var i=argCount;
                        while (i>0) {
                            i--;
                            newFrame.locals[argOffset+i]=stack.pop();
                        }
                        pushFrame(newFrame,addr);
                        pc = addr;
                        if (jit != null && onDebugLocation == null && jit.hasFunction(pc))
                            tryNativeFunction(jit);
                    case CALL_NATIVE:
                        var funcName:String = stack.pop();
                        var argCount = code.get(pc++);
                        if (profiler==null) handleCallNative(funcName,argCount);
                        else {
                            var start=haxe.Timer.stamp();
                            try { handleCallNative(funcName,argCount); }
                            catch (e:Dynamic) {
                                profiler.nativeCall(funcName,(haxe.Timer.stamp()-start)*1000.0);
                                throw e;
                            }
                            profiler.nativeCall(funcName,(haxe.Timer.stamp()-start)*1000.0);
                        }
                    case JMP:
                        var addr = code.getInt32(pc);
                        pc = addr;
                    case JMP_IF_FALSE:
                        var addr = code.getInt32(pc);
                        pc += 4;
                        var condition = stack.pop();
                        if (!condition) pc = addr;
                    case RET:
                        var frame=frames.pop();
                        finishJitSample(frame,jit);
                        profileLeave(false);
                        var reflected=reflectiveFrames.remove(frame);
                        if (frames.length==0) running=false;
                        else {
                            pc=frame.returnPC;
                            if (reflected) stack.push(null);
                        }
                        releaseFrame(frame);
                    case RETVAL:
                        var value=stack.pop();
                        var frame=frames.pop();
                        finishJitSample(frame,jit);
                        profileLeave(false);
                        reflectiveFrames.remove(frame);
                        pc=frame.returnPC;
                        releaseFrame(frame);
                        stack.push(value);
                    case CALL_MEMBER:
                        var site=pc-1;
                        var argCount=code.get(pc++);
                        // CALL_MEMBER stack layout: receiver, method name,
                        // then arguments. Native object methods still use
                        // Reflect.callMethod; Epsilon methods fill the
                        // frame directly without an argument-array copy.
                        var methodName:String=stack[stack.length-argCount-1];
                        var obj=stack[stack.length-argCount-2];
                        var method=Reflect.field(obj,methodName);
                        if (method!=null) {
                            var args=popArguments(argCount);
                            stack.pop();
                            stack.pop();
                            if (profiler==null) stack.push(Reflect.callMethod(obj,method,args));
                            else {
                                var start=haxe.Timer.stamp();
                                try { stack.push(Reflect.callMethod(obj,method,args)); }
                                catch (e:Dynamic) {
                                    profiler.nativeCall("member:"+methodName,(haxe.Timer.stamp()-start)*1000.0);
                                    throw e;
                                }
                                profiler.nativeCall("member:"+methodName,(haxe.Timer.stamp()-start)*1000.0);
                            }
                        } else {
                            var target=resolveMemberTarget(site,obj,methodName);
                            if (target!=null) {
                                if (profiler!=null && !profiler.hasName(target.addr))
                                    profiler.nameIfAbsent(target.addr,Std.string(target.tag)+"."+target.name);
                                if (jit!=null && jit.hasFunction(target.addr) &&
                                    tryInlineCall(jit,target.addr,argCount,1,target.count,2,null)) continue;
                                var frame=acquireFrame(pc,target.count);
                                var i=argCount;
                                while (i>0) {
                                    i--;
                                    frame.locals[i+1]=stack.pop();
                                }
                                stack.pop();
                                stack.pop();
                                frame.locals[0]=obj;
                                pushFrame(frame,target.addr);
                                pc=target.addr;
                                if (jit != null && jit.hasFunction(pc)) tryNativeFunction(jit);
                            } else {
                                for (i in 0...(argCount+2)) stack.pop();
                                Sys.println("Null Function Pointer");
                            }
                        }
                    case LOAD_FIELD:
                        var fieldName = stack.pop();
                        var obj = stack.pop();
                        var val = Reflect.field(obj, fieldName);
                        stack.push(val);
                    case STORE_FIELD:
                        var value = stack.pop();
                        var fieldName = stack.pop();
                        var obj = stack.pop();
                        Reflect.setField(obj, fieldName, value);
                    case PUSH_ARRAY:
                        var len = code.getInt32(pc);
                        pc += 4;
                        memory.arraysCreated++;
                        stack.push(popArguments(len));
                    case PUSH_MAP:
                        var count = code.getInt32(pc); pc += 4;
                        // Linear stack extraction, preserving source order and
                        // last-value-wins semantics for duplicate keys.
                        var pairs=popArguments(count*2);
                        var map = new EpsilonMap();
                        for (i in 0...count) map.set(pairs[i*2],pairs[i*2+1]);
                        memory.mapsCreated++;
                        stack.push(map);
                    case ARRAY_GET:
                        var index = stack.pop();
                        var array = stack.pop();
                        if (Std.isOfType(array,EpsilonMap)) stack.push((cast array:EpsilonMap).get(index));
                        else stack.push(array[index]);
                    case ARRAY_SET:
                        var value = stack.pop();
                        var index = stack.pop();
                        var array = stack.pop();
                        if (Std.isOfType(array,EpsilonMap)) (cast array:EpsilonMap).set(index,value);
                        else array[index] = value;
                        stack.push(array);
                    case PUSH_OBJECT:
                        memory.objectsCreated++;
                        stack.push({});
                    case DUP:
                        stack.push(stack[stack.length - 1]);
                    case STORE_FUNC_INFO:
                        var key=readStringOperand();
                        var addr = code.getInt32(pc);
                        pc += 4;
                        var localsCount = code.get(pc++);
                        functionMetadata.set(key, {addr: addr, localsCount: localsCount});
                        if (profiler!=null) profiler.name(addr,key);
                    default:
                        throw "Unknown opcode: " + op;
                }
            }
        } catch (error:Dynamic) {
            if (jit != null) {
                lastJitStats = jit.statistics();
                jit.close();
            }
            finishProfile(true);
            throw error;
        }
        if (jit != null) {
            lastJitStats = jit.statistics();
            jit.close();
        }
        finishProfile(false);
    }
}
