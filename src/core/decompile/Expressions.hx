package core.decompile;

import core.decompile.BytecodeReader.Instruction;
import core.decompile.ProgramAnalysis.Routine;
import haxe.ds.IntMap;
using StringTools;

typedef Value = {
    var text:String;
    var cls:Null<String>;
    var key:Null<String>;
    var call:Bool;
    var precedence:Int;
}

typedef Span = {
    var end:Int;
    var text:String;
    var condition:Int;
}

// Only balanced expressions are combined. Calls are not duplicated and
// expressions are never moved across labels or statement boundaries.
class Expressions {
    var analysis:ProgramAnalysis;
    var named:Map<String,Routine> = new Map();
    public var routine:Null<Routine>;
    public var classes(default,null):IntMap<String> = new IntMap();
    public var budget:Int = 0;
    public var sourceMode:Bool = false;
    public var projectMode:Bool = false;
    public var instanceFields:Map<String,Bool> = new Map();
    var globalFields:Map<String,Bool> = new Map();
    var parentClasses:Map<String,Bool> = new Map();
    public var sourceNames:IntMap<String> = new IntMap();
    var declarations:IntMap<Bool> = new IntMap();
    var staticCalls:IntMap<Bool> = new IntMap();

    public function new(analysis:ProgramAnalysis) {
        this.analysis = analysis;
        for (r in analysis.routines) named.set(r.name,r);
        if (analysis.reflection != null) for (name in Reflect.fields(analysis.reflection)) {
            var parent:Dynamic = get(clsMeta(name),"parent");
            if (Std.isOfType(parent,String)) parentClasses.set(cast parent,true);
        }
        for (i in analysis.program.instructions)
            if (i.op == "LOAD_GLOBAL" || i.op == "STORE_GLOBAL") globalFields.set(i.args[0],true);
        for (i in analysis.program.instructions)
            if (i.op == "CALL" || (i.op == "CALL_ARGS" && i.args[3] == 0)) staticCalls.set(i.args[0],true);
    }

    public static function get(obj:Dynamic, name:String):Dynamic {
        return obj != null && Reflect.isObject(obj) && !Std.isOfType(obj,Array) &&
            !Std.isOfType(obj,String) ? Reflect.field(obj,name) : null;
    }

    public function clsMeta(name:String):Dynamic return get(analysis.reflection,name);

    public function ctor(i:Null<Instruction>):Null<String> {
        if (i != null && i.op == "CALL_ARGS" && i.args[3] == 1) {
            var r = analysis.routines.get(i.args[0]);
            if (r != null && r.returns == "value" && clsMeta(r.name) != null) return r.name;
        }
        return null;
    }

    function parameterSlots(r:Routine):Int {
        var cls = r.name.split(".")[0];
        var cm = clsMeta(cls);
        if (cm == null) return -1;
        var name = r.name == cls ? "new" : r.name.substr(cls.length+1);
        var m = name == "new" ? get(cm,"ctor") : get(get(cm,"methods"),name);
        var arity:Dynamic = get(m,"arity");
        if (!Std.isOfType(arity,Int) || arity < 0 || arity > 255) return -1;
        var instance = name == "new" || get(m,"allowed") == true || r.names.get(0) == "this";
        if (!instance && !staticCalls.exists(r.address)) return -1;
        var n:Int = arity + (instance ? 1 : 0);
        return n <= r.count ? n : -1;
    }

    public function prepare(r:Null<Routine>):Void {
        routine = r;
        sourceNames = new IntMap();
        classes = new IntMap();
        declarations = new IntMap();
        budget = 2000000;
        if (r == null || r.end < 0) return;
        var previous:Null<Instruction> = null;
        var pc = r.address;
        var prefix = true;
        var invalid = new IntMap<Bool>();
        var seen = new IntMap<Bool>();
        var firstLocal = parameterSlots(r);
        while (pc < r.end) {
            var i = analysis.byPc.get(pc);
            if (i == null) break;
            if (pc != r.address && (analysis.labels.exists(pc) || analysis.routines.exists(pc))) prefix = false;
            if (["JMP","JMP_IF_FALSE","RET","RETVAL","HALT"].indexOf(i.op) >= 0) prefix = false;
            if (i.op == "STORE") {
                var slot:Int = i.args[0];
                if (prefix && !seen.exists(slot) && firstLocal >= 0 && slot >= firstLocal && slot < r.count) declarations.set(pc,true);
                seen.set(slot,true);
                var name = ctor(previous);
                if (classes.exists(slot)) {
                    if (name != classes.get(slot)) invalid.set(slot,true);
                } else if (prefix && name != null && !invalid.exists(slot)) classes.set(slot,name);
                else invalid.set(slot,true);
            }
            previous = i;
            pc = i.end;
        }
        for (slot in invalid.keys()) classes.remove(slot);
    }

    public function local(slot:Int):String {
        if (sourceMode && sourceNames.exists(slot)) return sourceNames.get(slot);
        return routine != null && routine.names.exists(slot) ? routine.names.get(slot) : "local_" + slot;
    }

    public static function ident(s:String):Bool return ~/^[A-Za-z_][A-Za-z0-9_]*$/.match(s);
    static function quote(v:Dynamic):String return haxe.Json.stringify(v);
    static function symbol(v:String):String return ~/^[A-Za-z_][A-Za-z0-9_.]*$/.match(v) ? v : "[" + quote(v) + "]";
    static function receiver(s:String):String return ~/^[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)*$/.match(s) ? s : "(" + s + ")";
    static function member(obj:Value,key:Value):Null<String> {
        return key.key != null && ident(key.key) ? receiver(obj.text) + "." + key.key : null;
    }
    static function val(text:String, ?cls:String, ?key:String, call:Bool = false, precedence:Int = 100):Value {
        return {text:text, cls:cls, key:key, call:call, precedence:precedence};
    }
    static function take(st:Array<Value>, n:Int):Null<Array<Value>> {
        return n < 0 || st.length < n ? null : st.splice(st.length-n,n);
    }
    static function args(values:Array<Value>):String return [for (v in values) v.text].join(", ");
    static function field(obj:Value,key:Value):String {
        var name = member(obj,key);
        return name != null ? name : "field(" + obj.text + ", " + key.text + ")";
    }

    // In project mode the compiler's declared non-polymorphic object types
    // also provide receiver evidence. Do not infer a class for dyn or generics.
    public function declaredClass(t:Dynamic,depth:Int = 0):Null<String> {
        if (depth > 32 || !projectMode || !Std.isOfType(t,String)) return null;
        var name:String = cast t;
        if (name.startsWith("array<") && name.endsWith(">")) {
            var inner = declaredClass(name.substr(6,name.length-7),depth+1);
            return inner == null ? null : "array<" + inner + ">";
        }
        return ident(name) && clsMeta(name) != null && !parentClasses.exists(name) ? name : null;
    }
    function fieldClass(obj:Value,key:Value):Null<String> {
        if (!projectMode || obj.cls == null || key.key == null) return null;
        var field = get(get(clsMeta(obj.cls),"fields"),key.key);
        if (field == null || globalFields.exists(obj.cls + "." + key.key)) return null;
        if (obj.text == "this") instanceFields.set(obj.cls + "." + key.key,true);
        return declaredClass(get(field,"type"));
    }
    function methodClass(r:Routine):Null<String> {
        if (!projectMode) return null;
        var dot = r.name.indexOf(".");
        if (dot < 0) return null;
        var meta = get(get(clsMeta(r.name.substr(0,dot)),"methods"),r.name.substr(dot+1));
        return declaredClass(get(meta,"ret"));
    }

    function resolve(cls:Null<String>, method:Null<String>, argc:Int):Null<Routine> {
        if (method == null) return null;
        var seen = new Map<String,Bool>();
        while (cls != null && !seen.exists(cls)) {
            seen.set(cls,true);
            var meta = clsMeta(cls);
            if (meta == null || get(get(meta,"fields"),method) != null) return null;
            var r = named.get(cls + "." + method);
            if (r != null) {
                var m = get(get(meta,"methods"),method);
                var ret:Dynamic = get(m,"ret");
                if ((get(m,"allowed") == true || (projectMode && r.names.get(0) == "this" && !staticCalls.exists(r.address))) && get(m,"arity") == argc &&
                    (r.returns == "value" || r.returns == "void") && Std.isOfType(ret,String) &&
                    (ret == "void") == (r.returns == "void")) return r;
                return null;
            }
            var parent:Dynamic = get(meta,"parent");
            cls = Std.isOfType(parent,String) ? cast parent : null;
        }
        return null;
    }

    static function bin(op:String):Null<String> {
        return switch (op) {
            case "ADD": "+"; case "SUB": "-"; case "MUL": "*"; case "DIV": "/";
            case "MOD": "%"; case "LT": "<"; case "GT": ">"; case "LE": "<=";
            case "GE": ">="; case "EQ": "=="; case "NE": "!="; case "AND": "&&";
            case "OR": "||"; case "XOR": "xor"; default: null;
        };
    }

    // Epsilon groups all logical operators together, and all comparisons
    // together. Keep right-associated expressions parenthesized.
    static function precedence(op:String):Int {
        return switch (op) {
            case "AND","OR","XOR": 1;
            case "LT","GT","LE","GE","EQ","NE": 2;
            case "ADD","SUB": 3;
            default: 4;
        };
    }
    static function operand(v:Value,p:Int,right:Bool):String {
        return v.precedence < p || (right && v.precedence == p) ? "(" + v.text + ")" : v.text;
    }
    static function sourceFloat(s:String):String {
        var pieces = s.toLowerCase().split("e");
        if (pieces.length == 1) return s.indexOf(".") < 0 ? s + ".0" : s;
        var exponent = Std.parseInt(pieces[1]);
        var m = pieces[0];
        var sign = m.startsWith("-") ? "-" : "";
        if (sign != "") m = m.substr(1);
        var dot = m.indexOf(".");
        if (dot < 0) dot = m.length;
        var digits = m.replace(".","");
        var pos = dot + exponent;
        if (pos <= 0) return sign + "0." + "".rpad("0",-pos) + digits;
        if (pos >= digits.length) return sign + digits.rpad("0",pos) + ".0";
        return sign + digits.substr(0,pos) + "." + digits.substr(pos);
    }

    // null: unsupported; "": expression; nonempty: complete void call.
    function step(i:Instruction, st:Array<Value>):Null<String> {
        var a = i.args;
        var op = bin(i.op);
        if (op != null) {
            var v = take(st,2);
            if (v == null) return null;
            if (sourceMode) {
                var p = precedence(i.op);
                st.push(val(operand(v[0],p,false) + " " + op + " " + operand(v[1],p,true),null,null,false,p));
            } else st.push(val("(" + v[0].text + " " + op + " " + v[1].text + ")"));
        } else switch (i.op) {
            case "PUSH_INT", "PUSH_BOOL":
                if (sourceMode && i.op == "PUSH_INT" && a[0] == -2147483647 - 1) return null;
                st.push(val(quote(a[0])));
            case "PUSH_STRING":
                var text = quote(a[0]);
                if (sourceMode && ~/\\u[0-9a-fA-F]{4}/.match(text)) return null;
                st.push(val(text,null,a[0]));
            case "PUSH_FLOAT":
                var f:Float = a[0];
                if (sourceMode && !Math.isFinite(f)) return null;
                var text = Std.string(f);
                if (Math.isNaN(f)) text = "NaN";
                else if (!Math.isFinite(f)) text = f < 0 ? "-Infinity" : "Infinity";
                else if (text.indexOf(".") < 0 && text.toLowerCase().indexOf("e") < 0) text += ".0";
                st.push(val(sourceMode ? sourceFloat(text) : text));
            case "PUSH_NULL": st.push(val("null"));
            case "PUSH_OBJECT": if (sourceMode) return null; st.push(val("object()"));
            case "LOAD": st.push(val(local(a[0]),classes.get(a[0])));
            case "LOAD_GLOBAL": if (sourceMode) return null; st.push(val("global(" + quote(a[0]) + ")"));
            case "ARRAY_GET","LOAD_FIELD":
                var v = take(st,2);
                if (v == null) return null;
                if (sourceMode && i.op == "LOAD_FIELD" && member(v[0],v[1]) == null) return null;
                var resultClass:Null<String> = null;
                if (projectMode) {
                    if (i.op == "LOAD_FIELD") resultClass = fieldClass(v[0],v[1]);
                    else if (v[0].cls != null && v[0].cls.startsWith("array<") && v[0].cls.endsWith(">"))
                        resultClass = v[0].cls.substr(6,v[0].cls.length-7);
                }
                st.push(val(i.op == "ARRAY_GET" ? receiver(v[0].text) + "[" + v[1].text + "]" : field(v[0],v[1]),resultClass));
            case "PUSH_ARRAY","PUSH_MAP":
                var n:Int = a[0];
                if (n > 4096) return null;
                var v = take(st,i.op == "PUSH_ARRAY" ? n : n*2);
                if (v == null) return null;
                if (i.op == "PUSH_ARRAY") st.push(val("[" + args(v) + "]"));
                else {
                    var pairs = [for (j in 0...n) v[j*2].text + ": " + v[j*2+1].text];
                    st.push(val("{" + pairs.join(", ") + "}"));
                }
            case "CALL","CALL_ARGS":
                var r = analysis.routines.get(a[0]);
                var n:Int = i.op == "CALL_ARGS" ? a[2] : 0;
                var offset:Int = i.op == "CALL_ARGS" ? a[3] : 0;
                var cls = ctor(i);
                if (r == null || (r.returns != "value" && r.returns != "void") || (offset != 0 && cls == null)) return null;
                var v = take(st,n);
                if (v == null) return null;
                if (sourceMode && !~/^[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)?$/.match(r.name)) return null;
                var text = (cls != null ? "new " : "") + symbol(r.name) + "(" + args(v) + ")";
                if (r.returns == "void") return st.length == 0 ? text : null;
                st.push(val(text,cls != null ? cls : methodClass(r),null,true));
            case "CALL_NATIVE":
                var n:Int = a[0];
                var v = take(st,n+1);
                if (v == null || v[n].key == null) return null;
                var key = v[n];
                var text = args(v.slice(0,n));
                var method = switch (key.key) {
                    case "std_convert_to_int": "toInt";
                    case "std_convert_to_float": "toFloat";
                    case "std_convert_to_str": "toString";
                    case "std_convert_to_bool": "toBool";
                    default: null;
                };
                if (sourceMode && (n != 1 || method == null)) return null;
                st.push(val(n == 1 && method != null ? "Convert." + method + "(" + text + ")" :
                    "native(" + key.text + ", [" + text + "])",null,null,true));
            case "CALL_MEMBER":
                var n:Int = a[0];
                var v = take(st,n+2);
                if (v == null) return null;
                var name = member(v[0],v[1]);
                if (name == null || v[0].cls == null) return null;
                var r = resolve(v[0].cls,v[1].key,n);
                if (r == null) return null;
                var text = name + "(" + args(v.slice(2)) + ")";
                if (r.returns == "void") return st.length == 0 ? text : null;
                st.push(val(text,methodClass(r),null,true));
            default: return null;
        }
        if (st.length > 4096 || (st.length > 0 && st[st.length-1].text.length > 262144)) return null;
        return "";
    }

    static function span(end:Int,text:String,condition:Int = -1):Span return {end:end,text:text,condition:condition};

    public function scan(start:Int,limit:Int,conditionOnly:Bool = false):Null<Span> {
        var pc = start;
        var st:Array<Value> = [];
        for (_ in 0...512) {
            if (--budget < 0 || pc >= limit) return null;
            var i = analysis.byPc.get(pc);
            if (i == null || i.end > limit) return null;
            if (pc != start && (analysis.labels.exists(pc) || analysis.routines.exists(pc))) return null;
            var a = i.args;
            if (i.op == "JMP_IF_FALSE") return st.length == 1 ? span(i.end,st[0].text,pc) : null;
            if (!conditionOnly) {
                if (st.length == 1) {
                    var text = st[0].text;
                    switch (i.op) {
                        case "STORE": return span(i.end,(declarations.exists(pc) ? "var " : "") + local(a[0]) + " = " + text);
                        case "STORE_GLOBAL":
                            if (sourceMode || a[0] == "__epsilon_reflection__") return null;
                            return span(i.end,"global(" + quote(a[0]) + ") = " + text);
                        case "PRINT": return span(i.end,"println(" + text + ")");
                        case "RETVAL": return span(i.end,"return " + text);
                        case "POP": if (sourceMode && !st[0].call) return null; return span(i.end,st[0].call ? text : "discard(" + text + ")");
                        default:
                    }
                }
                if (i.op == "STORE_FIELD" && st.length == 3) {
                    if (sourceMode && (member(st[0],st[1]) == null || st[1].key == "__tag__")) return null;
                    if (projectMode) fieldClass(st[0],st[1]);
                    return span(i.end,field(st[0],st[1]) + " = " + st[2].text);
                }
                if (i.op == "ARRAY_SET" && st.length == 3) {
                    var next = analysis.byPc.get(i.end);
                    if (next != null && next.end <= limit && next.op == "POP" &&
                        !analysis.labels.exists(next.pc) && !analysis.routines.exists(next.pc))
                        return span(next.end,receiver(st[0].text) + "[" + st[1].text + "] = " + st[2].text);
                    return null;
                }
            }
            var result = step(i,st);
            if (result == null) return null;
            if (result != "") return conditionOnly ? null : span(i.end,result);
            pc = i.end;
        }
        return null;
    }
}
