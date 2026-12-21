package core.decompile;

import core.decompile.BytecodeReader.Instruction;
import core.decompile.ProgramAnalysis.Routine;
import haxe.ds.IntMap;
using StringTools;

/** Recover a source candidate for one class. Unsupported VM constructs fail
    atomically instead of being replaced by pseudo-instructions. */
class SourceRecovery {
    var a:ProgramAnalysis;
    var expressions:Expressions;
    var flow:ControlFlow;
    var declarations:Declarations;
    var named:Map<String,Routine> = new Map();
    var dependencies:Map<String,Bool> = new Map();
    var staticCalls:IntMap<Bool> = new IntMap();
    var ever:IntMap<Bool>;
    var out:StringBuf;
    var current:Routine;
    var cls:String;
    var locations:Bool;
    var projectMode:Bool;

    public function new(a:ProgramAnalysis, locations:Bool = false, projectMode:Bool = false) {
        this.a = a;
        this.locations = locations;
        this.projectMode = projectMode;
        expressions = new Expressions(a);
        expressions.sourceMode = true;
        expressions.projectMode = projectMode;
        flow = new ControlFlow(a,expressions);
        declarations = new Declarations(a);
        for (r in a.routines) named.set(r.name,r);
        for (i in a.program.instructions)
            if (i.op == "CALL" || (i.op == "CALL_ARGS" && i.args[3] == 0))
                staticCalls.set(i.args[0],true);
    }

    static function get(obj:Dynamic,k:String):Dynamic return Expressions.get(obj,k);
    static function valid(n:Dynamic):Bool {
        return Std.isOfType(n,String) && Expressions.ident(cast n) &&
            ("var fn struct class extends ovr override return pub priv stat static if else while for in continue break true false null this new enum int float str bool void dyn import extern native and or xor").split(" ").indexOf(cast n) < 0;
    }
    function fail(pc:Int,msg:String):Dynamic {
        throw "Source recovery: " + current.name + " at " + ProgramAnalysis.label(pc) + ": " + msg +
            ". Use --classes for pseudocode.";
    }
    function line(depth:Int,s:String):Void {
        out.add("".rpad(" ",depth*4) + s + "\n");
    }
    function location(pc:Int,depth:Int):Void {
        if (!locations || !a.debugAt.exists(pc)) return;
        for (d in a.debugAt.get(pc))
            line(depth,"// source " + haxe.Json.stringify(get(d,"file")) + ":" + haxe.Json.stringify(get(d,"line")));
    }
    function typeName(t:Dynamic,allowVoid:Bool = false):String {
        if (!Std.isOfType(t,String)) throw "Source recovery: missing type metadata";
        var s:String = cast t;
        // Parse the small, unambiguous type grammar. Do not silently substitute dyn.
        var p = 0;
        var word = ~/^[A-Za-z_][A-Za-z0-9_]*/;
        function readType(depth:Int):Void {
            if (depth > 32 || !word.match(s.substr(p))) throw "Source recovery: unsupported type " + s;
            var n = word.matched(0); p += n.length;
            if (n == "void") {
                if (!allowVoid || depth != 0 || p != s.length) throw "Source recovery: invalid void type";
                return;
            }
            if (n == "array" || n == "map") {
                if (s.charAt(p++) != "<") throw "Source recovery: incomplete container type " + s;
                readType(depth+1);
                if (n == "map") {
                    if (s.charAt(p++) != ",") throw "Source recovery: invalid map type " + s;
                    readType(depth+1);
                }
                if (s.charAt(p++) != ">") throw "Source recovery: invalid container type " + s;
            } else if (["int","float","str","bool","dyn"].indexOf(n) < 0) {
                if (!valid(n) || get(a.reflection,n) == null) throw "Source recovery: unknown type " + n;
                if (n != cls) dependencies.set(n,true);
            }
        }
        s = ~/\s+/g.replace(s,"");
        readType(0);
        if (p != s.length) throw "Source recovery: unsupported type " + s;
        return s;
    }

    public function choose(?filter:String):String {
        if (filter != null) {
            var n = filter.endsWith(".*") ? filter.substr(0,filter.length-2) : filter.split(".")[0];
            if (!valid(n) || get(a.reflection,n) == null ||
                (filter.indexOf(".") >= 0 && !filter.endsWith(".*") && !named.exists(filter)))
                throw "Source recovery: no matching class for " + filter;
            return n;
        }
        var code = a.program.instructions;
        if (code.length >= 2) {
            var last = code[code.length-1];
            var call = code[code.length-2];
            if (last.op == "HALT" && call.op == "CALL") {
                var r = a.routines.get(call.args[0]);
                if (r != null && r.name.endsWith(".main")) {
                    var n = declarations.owner(r);
                    if (n != null) return n;
                }
            }
        }
        throw "Source recovery: entry class unknown; select --function Class.*";
    }

    function copyScope(s:IntMap<Bool>):IntMap<Bool> {
        var c = new IntMap<Bool>();
        for (k in s.keys()) c.set(k,true);
        return c;
    }

    // Validate all instructions in a recovered span, including references in
    // branch conditions. The first STORE is a declaration in its lexical block.
    function validate(start:Int,end:Int,scope:IntMap<Bool>):Bool {
        var pc = start;
        var declare = false;
        while (pc < end) {
            var i = a.byPc.get(pc);
            if (i == null || i.end > end) fail(pc,"invalid instruction span");
            switch (i.op) {
                case "LOAD":
                    if (!scope.exists(i.args[0])) fail(pc,"local " + expressions.local(i.args[0]) + " used outside its recovered scope");
                case "STORE":
                    var slot:Int = i.args[0];
                    if (slot >= current.count || (slot == 0 && expressions.local(slot) == "this"))
                        fail(pc,"invalid local assignment");
                    if (!scope.exists(slot)) {
                        if (ever.exists(slot)) fail(pc,"local slot shared across disjoint scopes");
                        ever.set(slot,true); scope.set(slot,true); declare = true;
                    }
                case "CALL","CALL_ARGS":
                    var r = a.routines.get(i.args[0]);
                    var owner = r == null ? null : declarations.owner(r);
                    if (owner == null || r.callback) fail(pc,"unknown direct call target");
                    if (owner != cls) dependencies.set(owner,true);
                default:
            }
            pc = i.end;
        }
        return declare;
    }

    function range(start:Int,end:Int,scope:IntMap<Bool>,depth:Int,constructor:Bool):Void {
        var pc = start;
        while (pc < end) {
            var i = a.byPc.get(pc);
            if (i == null) fail(pc,"missing instruction");
            if (flow.needsLabel(pc, current.skip)) fail(pc,"unstructured control flow");
            var shape = flow.shapes.get(pc);
            if (shape != null && shape.end <= end) {
                validate(pc,shape.body,scope);
                location(pc,depth);
                line(depth,shape.kind + " (" + shape.expr + ") {");
                range(shape.body,shape.thenEnd,copyScope(scope),depth+1,constructor);
                if (shape.elseStart >= 0) {
                    line(depth,"} else {");
                    range(shape.elseStart,shape.end,copyScope(scope),depth+1,constructor);
                }
                line(depth,"}");
                pc = shape.end;
                continue;
            }
            if (i.op == "RET") {
                if (constructor) fail(pc,"early constructor return");
                if (i.end != current.end) {
                    if (current.returns != "void") fail(pc,"unexpected empty return");
                    location(pc,depth); line(depth,"return;");
                }
                pc = i.end;
                continue;
            }
            var span = expressions.scan(pc,end);
            if (span == null || span.condition >= 0) fail(pc,"unsupported expression or branch starting with " + i.op);
            if (constructor && span.text.startsWith("return ")) fail(pc,"early constructor return");
            var declare = validate(pc,span.end,scope);
            var statement = span.text.startsWith("var ") ? span.text.substr(4) : span.text;
            location(pc,depth);
            line(depth,(declare ? "var " : "") + statement + ";");
            pc = span.end;
        }
        if (flow.needsLabel(end,current.skip)) fail(end,"unstructured branch to block boundary");
    }

    function routine(r:Routine,meta:Dynamic,constructor:Bool):Void {
        current = r;
        if (r.callback || r.end < 0 || r.count < 0) fail(r.address,"routine boundary or signature unknown");
        var types:Dynamic = get(meta,"types");
        if (!Std.isOfType(types,Array)) fail(r.address,"missing parameter types");
        var ts:Array<Dynamic> = cast types;
        if (ts.length != get(meta,"arity") || ts.length > 255) fail(r.address,"invalid arity");
        var instance = constructor || get(meta,"allowed") == true || r.names.get(0) == "this";
        if (!instance && !staticCalls.exists(r.address)) fail(r.address,"cannot determine static or instance declaration");
        if (instance && get(meta,"allowed") != true && !projectMode) fail(r.address,"nonpublic constructor/method metadata is ambiguous");
        var offset = instance ? 1 : 0;
        if (offset+ts.length > r.count) fail(r.address,"invalid parameter slots");
        var ret = constructor ? cls : typeName(get(meta,"ret"),true);
        if ((ret == "void" ? "void" : "value") != r.returns) fail(r.address,"return metadata does not match bytecode");
        var scope = new IntMap<Bool>();
        expressions.prepare(r);
        // Allocate valid, unique source names across all slots; slot zero is this
        // only for an instance routine, regardless of unavailable EDB names.
        var used = new Map<String,Bool>();
        if (instance) {
            expressions.sourceNames.set(0,"this");
            scope.set(0,true);
            used.set("this",true);
            expressions.classes.set(0,cls);
        }
        for (slot in offset...r.count) {
            var name = expressions.local(slot);
            if (!valid(name) || used.exists(name)) name = "recovered_slot_" + slot;
            while (used.exists(name)) name += "_";
            used.set(name,true);
            expressions.sourceNames.set(slot,name);
        }
        var params:Array<String> = [];
        for (j in 0...ts.length) {
            var slot = j+offset;
            params.push(expressions.local(slot) + ": " + typeName(ts[j]));
            scope.set(slot,true);
            if (projectMode) {
                var t = expressions.declaredClass(ts[j]);
                if (t != null) {
                    var assigned = false;
                    var pc = r.address;
                    while (pc < r.end) {
                        var i = a.byPc.get(pc);
                        if (i == null) break;
                        if (i.op == "STORE" && i.args[0] == slot) assigned = true;
                        pc = i.end;
                    }
                    if (!assigned) expressions.classes.set(slot,t);
                }
            }
        }
        // A constructor uses the VM's synthetic allocation and tag/return
        // sequence; only remove a byte-for-byte recognized envelope.
        var start = r.address;
        var end = r.end;
        if (constructor) {
            var body:Array<Instruction> = [];
            var pc = start;
            while (pc < end) {
                var i = a.byPc.get(pc);
                if (i == null || i.end > end) fail(pc,"invalid constructor");
                body.push(i); pc = i.end;
            }
            var n = body.length;
            if (n < 8 || body[0].op != "PUSH_OBJECT" || body[1].op != "STORE" || body[1].args[0] != 0 ||
                body[n-6].op != "LOAD" || body[n-6].args[0] != 0 ||
                body[n-5].op != "PUSH_STRING" || body[n-5].args[0] != "__tag__" ||
                body[n-4].op != "PUSH_STRING" || body[n-4].args[0] != cls ||
                body[n-3].op != "STORE_FIELD" || body[n-2].op != "LOAD" || body[n-2].args[0] != 0 ||
                body[n-1].op != "RETVAL") fail(start,"unrecognized constructor envelope");
            start = body[1].end; end = body[n-6].pc;
            if (a.labels.exists(body[1].pc)) fail(body[1].pc,"jump into constructor prologue");
            for (j in (n-5)...n) if (a.labels.exists(body[j].pc)) fail(body[j].pc,"jump into constructor epilogue");
            if (start == end && ts.length == 0 && get(meta,"allowed") == true) return;
        }
        ever = copyScope(scope);
        flow.plan(start,end,true);
        expressions.budget = 2000000;
        var name = constructor ? "new" : r.name.substr(cls.length+1);
        if (!constructor && !valid(name)) fail(r.address,"invalid method name");
        line(1,(instance && get(meta,"allowed") != true ? "priv " : "pub ") + (instance ? "" : "stat ") +
            "fn " + name + "(" + params.join(", ") + ")" + (constructor ? "" : ": " + ret) + " {");
        range(start,end,scope,2,constructor);
        line(1,"}");
        out.add("\n");
    }

    function imports():Array<String> {
        var paths = new Map<String,Map<String,Bool>>();
        var std = new Map<String,Bool>();
        var pattern = ~/(^|\/)packages\/([A-Za-z_][A-Za-z0-9_]*)\/(?:src\/)?((?:[A-Za-z_][A-Za-z0-9_]*\/)*[A-Za-z_][A-Za-z0-9_]*)\.eps$/;
        var stdPath = ~/(^|\/)std\/([A-Za-z_][A-Za-z0-9_]*)\.eps$/;
        for (ds in a.debugAt) for (d in ds) {
            var fn:Dynamic = get(d,"functionName");
            var file:Dynamic = get(d,"file");
            if (!Std.isOfType(fn,String) || !Std.isOfType(file,String)) continue;
            var owner = (cast fn:String).split(".")[0];
            var path = (cast file:String).replace("\\","/");
            if (!dependencies.exists(owner)) continue;
            if (pattern.match(path)) {
                if (!paths.exists(owner)) paths.set(owner,new Map<String,Bool>());
                paths.get(owner).set(pattern.matched(2) + "." + pattern.matched(3).replace("/","."),true);
            } else if (stdPath.match(path) && owner == stdPath.matched(2)) std.set(owner,true);
        }
        var result = new Map<String,Bool>();
        for (n in dependencies.keys()) {
            if (paths.exists(n)) {
                var list = [for (p in paths.get(n).keys()) p];
                if (list.length != 1 || std.exists(n)) throw "Source recovery: ambiguous import for " + n;
                result.set(list[0],true);
            } else if (!std.exists(n)) throw "Source recovery: unresolved dependency " + n + "; package debug path unavailable";
        }
        var list = [for (p in result.keys()) p];
        list.sort(Reflect.compare);
        return list;
    }

    public function recoverClass(name:String):{body:String, dependencies:Array<String>} {
        cls = choose(name);
        dependencies = new Map();
        out = new StringBuf();
        var meta = get(a.reflection,cls);
        if (get(meta,"parent") != null) throw "Source recovery: inheritance is not supported";
        expressions.instanceFields = new Map();
        var fields = get(meta,"fields");
        var methods = get(meta,"methods");
        if (fields == null || methods == null) throw "Source recovery: class metadata incomplete";
        var ctor = named.get(cls);
        if (ctor == null) throw "Source recovery: constructor metadata or body missing for " + cls;
        routine(ctor,get(meta,"ctor"),true);
        for (r in a.ordered()) if (r.name.startsWith(cls + ".")) {
            var m = get(methods,r.name.substr(cls.length+1));
            if (m == null) throw "Source recovery: missing method metadata for " + r.name;
            routine(r,m,false);
        }
        for (name in Reflect.fields(methods)) if (!named.exists(cls + "." + name))
            throw "Source recovery: method body missing (possibly extern) for " + cls + "." + name;
        var body = out.toString();
        out = new StringBuf();
        line(0,"class " + cls + " {");
        var fs = Reflect.fields(fields); fs.sort(Reflect.compare);
        for (name in fs) {
            var f = get(fields,name);
            var pub = get(f,"allowed") == true;
            if (!valid(name) || (!pub && !(projectMode && expressions.instanceFields.exists(cls + "." + name))))
                throw "Source recovery: ambiguous static/private field " + cls + "." + name;
            line(1,(pub ? "pub " : "priv ") + "var " + name + ": " + typeName(get(f,"type")) + ";");
        }
        if (fs.length > 0) out.add("\n");
        out.add(body);
        line(0,"}");
        var deps = [for (n in dependencies.keys()) n];
        deps.sort(Reflect.compare);
        return {body:out.toString(),dependencies:deps};
    }

    public static function header():String {
        return "// Epsilon decompiler 0.5.0 - recovered source candidate\n" +
            "// Local types are inferred; static access is reconstructed as public.\n" +
            "// Verify with epsilon check before executing.\n\n";
    }

    public function recover(?filter:String):String {
        var result = recoverClass(choose(filter));
        var prefix = header();
        var list = imports();
        for (p in list) prefix += "import " + p + ";\n";
        return prefix + (list.length > 0 ? "\n" : "") + result.body;
    }
}
