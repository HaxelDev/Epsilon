package core.stdlib;
import haxe.ds.StringMap;
class JsonRuntime {
    public static function parse(s:String):Dynamic return new core.json.JsonParser(s).parse();
    public static function stringify(v:Dynamic):String return encode(v,0);
    static function quote(s:String):String {
        var b = new StringBuf(); b.add('"');
        for(i in 0...s.length) {
            var c = s.charAt(i);
            switch(c) {
                case '"': b.add('\\"'); case "\\": b.add("\\\\");
                default: var n = s.charCodeAt(i); if(n < 32) b.add("\\u" + StringTools.hex(n,4)) else b.add(c);
            }
        }
        b.add('"'); return b.toString();
    }
    static function encode(v:Dynamic,depth:Int):String {
        if(depth > 256) throw "JSON nesting limit or circular reference";
        if(v == null) return "null";
        if(Std.isOfType(v,String)) return quote(v);
        if(Std.isOfType(v,Bool)) return v ? "true" : "false";
        if(Std.isOfType(v,Int) || Std.isOfType(v,Float)) { if(!Math.isFinite(v)) throw "Non-finite JSON number"; return Std.string(v); }
        if(Std.isOfType(v,Array)) { var a:Array<Dynamic> = cast v; return "[" + [for(x in a) encode(x,depth+1)].join(",") + "]"; }
        if(Std.isOfType(v,StringMap)) { var m:StringMap<Dynamic> = cast v; return "{" + [for(k in m.keys()) quote(k)+":"+encode(m.get(k),depth+1)].join(",") + "}"; }
        if (Reflect.isObject(v) && Reflect.hasField(v,"__tag__")) {
            var keys = Reflect.fields(v).filter(k -> !StringTools.startsWith(k,"__"));
            keys.sort(Reflect.compare);
            return "{" + [for(k in keys) quote(k)+":"+encode(Reflect.field(v,k),depth+1)].join(",") + "}";
        }
        throw "Unsupported JSON value";
    }
    static function convert(v:Dynamic,t:String,schemas:StringMap<Dynamic>,path:String,depth:Int):Dynamic {
        if (depth > 256) throw "Struct nesting limit at " + path;
        if (t == "dyn") return v;
        if (t == "str" && Std.isOfType(v,String)) return v;
        if (t == "bool" && Std.isOfType(v,Bool)) return v;
        if ((t == "int" || t == "float") && (Std.isOfType(v,Int) || Std.isOfType(v,Float))) {
            var n:Float = v;
            if (t == "float" && Math.isFinite(n)) return n;
            if (t == "int" && n >= -2147483648.0 && n <= 2147483647.0 && Math.floor(n) == n) return Std.int(n);
        }
        if (StringTools.startsWith(t,"array<") && Std.isOfType(v,Array)) {
            var a:Array<Dynamic> = cast v;
            var inner = t.substring(6,t.length-1);
            return [for(i in 0...a.length) convert(a[i],inner,schemas,path+"["+i+"]",depth+1)];
        }
        if (schemas.exists(t) && Std.isOfType(v,StringMap)) {
            var input:StringMap<Dynamic> = cast v;
            var fields:Array<Dynamic> = cast schemas.get(t);
            var result:Dynamic = {};
            Reflect.setField(result,"__tag__",t);
            for (f in fields) {
                var field:StringMap<Dynamic> = cast f;
                var name:String = field.get("name");
                var fieldPath = path+"."+name;
                if (!input.exists(name) && field.get("optional") != true) throw "Missing required field: " + fieldPath;
                var item = input.exists(name) ? input.get(name) : field.get("value");
                Reflect.setField(result,name,convert(item,field.get("type"),schemas,fieldPath,depth+1));
            }
            for (key in input.keys()) if (!Reflect.hasField(result,key) || StringTools.startsWith(key,"__")) throw "Unknown field: " + path+"."+key;
            return result;
        }
        throw "Expected " + t + " at " + path;
    }
    static function typed(text:String,t:String,schema:String):Dynamic {
        var schemas:StringMap<Dynamic> = cast parse(schema);
        return convert(parse(text),t,schemas,"$",0);
    }
    public static function register(vm:core.VM):Void {
        vm.addNative("std_json_typed_parse", a -> typed(a[0],a[1],a[2]));
        vm.addNative("std_json_typed_load", a -> typed(sys.io.File.getContent(a[0]),a[1],a[2]));
        vm.addNative("std_json_load", a -> parse(sys.io.File.getContent(a[0])));
        vm.addNative("std_json_save", a -> { sys.io.File.saveContent(a[0],stringify(a[1])); return null; });
        vm.addNative("std_json_parse", a -> parse(a[0]));
        vm.addNative("std_json_stringify", a -> stringify(a[0]));
        vm.addNative("std_json_valid", a -> { try { parse(a[0]); return true; } catch(e:Dynamic) { return false; } });
        vm.addNative("std_json_get", a -> { var m:StringMap<Dynamic> = cast a[0]; return m.get(a[1]); });
        vm.addNative("std_json_has", a -> { var m:StringMap<Dynamic> = cast a[0]; return m.exists(a[1]); });
        vm.addNative("std_json_set", a -> { var m:StringMap<Dynamic> = cast a[0]; m.set(a[1],a[2]); return null; });
        vm.addNative("std_json_object", a -> new StringMap<Dynamic>());
        vm.addNative("std_json_array", a -> new Array<Dynamic>());
        vm.addNative("std_json_at", a -> { var arr:Array<Dynamic> = cast a[0]; return arr[a[1]]; });
        vm.addNative("std_json_push", a -> { var arr:Array<Dynamic> = cast a[0]; arr.push(a[1]); return null; });
    }
}
