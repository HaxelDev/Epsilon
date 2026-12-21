package core.decompile;

import core.decompile.ProgramAnalysis.Routine;
import haxe.ds.IntMap;
using StringTools;

class Declarations {
    var analysis:ProgramAnalysis;
    var staticCalls:IntMap<Bool> = new IntMap();

    public function new(analysis:ProgramAnalysis) {
        this.analysis = analysis;
        for (i in analysis.program.instructions)
            if (i.op == "CALL" || (i.op == "CALL_ARGS" && i.args[3] == 0)) staticCalls.set(i.args[0],true);
    }

    static function get(obj:Dynamic,name:String):Dynamic return Expressions.get(obj,name);
    static function valid(name:Dynamic):Bool return Std.isOfType(name,String) && Expressions.ident(cast name);
    static function typeName(t:Dynamic):String {
        return Std.isOfType(t,String) && ~/^[A-Za-z_][A-Za-z0-9_.,<> ]*$/.match(cast t) ? cast t : "dyn";
    }

    public function owner(r:Routine):Null<String> {
        var cls = r.name.split(".")[0];
        return valid(cls) && get(analysis.reflection,cls) != null ? cls : null;
    }

    public function classHeader(cls:String):String {
        var parent = get(get(analysis.reflection,cls),"parent");
        return "class " + cls + (valid(parent) ? " extends " + parent : "") + " {";
    }

    public function fields(cls:String):Array<String> {
        var f = get(get(analysis.reflection,cls),"fields");
        if (f == null || !Reflect.isObject(f) || Std.isOfType(f,Array) || Std.isOfType(f,String)) return [];
        var names = Reflect.fields(f);
        names.sort(Reflect.compare);
        var out:Array<String> = [];
        for (name in names) if (valid(name)) {
            var m = get(f,name);
            if (m == null) continue;
            var pub = get(m,"allowed") == true;
            out.push((pub ? "pub " : "") + "var " + name + ": " + typeName(get(m,"type")) + ";" +
                (pub ? "" : " // access/static unknown"));
        }
        return out;
    }

    public function signature(r:Routine,grouped:Bool):Null<String> {
        var cls = owner(r);
        if (cls == null) return null;
        var name = r.name == cls ? "new" : r.name.substr(cls.length+1);
        if (!valid(name)) return null;
        var cm = get(analysis.reflection,cls);
        var m = name == "new" ? get(cm,"ctor") : get(get(cm,"methods"),name);
        var ts:Dynamic = get(m,"types");
        if (!Std.isOfType(ts,Array)) return null;
        var types:Array<Dynamic> = cast ts;
        if (types.length != get(m,"arity") || types.length > 255) return null;
        var instance = name == "new" || get(m,"allowed") == true || r.names.get(0) == "this";
        var stat = !instance && staticCalls.exists(r.address);
        var offset = instance ? 1 : stat ? 0 : -1;
        if (offset >= 0 && r.count >= 0 && offset + types.length > r.count) return null;
        var params:Array<String> = [];
        for (j in 0...types.length) {
            var slot = j+offset;
            var n = offset < 0 ? "arg_" + j : r.names.exists(slot) ? r.names.get(slot) : "local_" + slot;
            params.push(n + ": " + typeName(types[j]));
        }
        var modifier = (get(m,"allowed") == true ? "pub " : "") + (stat ? "stat " : "");
        var ret = name == "new" ? "" : ": " + typeName(get(m,"ret"));
        return modifier + "fn " + (grouped ? name : r.name) + "(" + params.join(", ") + ")" + ret + " {" +
            (offset < 0 ? " // receiver/parameter slots unknown" : "");
    }

    public function imports(selected:Array<Routine>):Array<String> {
        var referenced = new Map<String,Bool>();
        var own = new Map<String,Bool>();
        for (r in selected) {
            var cls = owner(r);
            if (cls != null) own.set(cls,true);
            var pc = r.address;
            while (pc < r.end) {
                var i = analysis.byPc.get(pc);
                if (i == null) break;
                if (i.op == "CALL" || i.op == "CALL_ARGS") {
                    var target = analysis.routines.get(i.args[0]);
                    if (target != null) {
                        var name = owner(target);
                        if (name != null) referenced.set(name,true);
                    }
                }
                pc = i.end;
            }
        }
        var suggestions = new Map<String,Bool>();
        var path = ~/(^|\/)packages\/([A-Za-z_][A-Za-z0-9_]*)\/(?:src\/)?((?:[A-Za-z_][A-Za-z0-9_]*\/)*[A-Za-z_][A-Za-z0-9_]*)\.eps$/;
        for (ds in analysis.debugAt) for (d in ds) {
            var source:Dynamic = get(d,"file");
            var fn:Dynamic = get(d,"functionName");
            if (!Std.isOfType(source,String) || !Std.isOfType(fn,String)) continue;
            var name = (cast fn:String).split(".")[0];
            if (!referenced.exists(name) || own.exists(name)) continue;
            if (path.match((cast source:String).replace("\\","/")))
                suggestions.set(path.matched(2) + "." + path.matched(3).replace("/","."),true);
        }
        var out = [for (name in suggestions.keys()) name];
        out.sort(Reflect.compare);
        return out;
    }
}
