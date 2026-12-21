package compiler;
class MapType {
    public static function isMap(t:String):Bool return t != null && StringTools.startsWith(t,"map<");
    public static function parts(t:String):Array<String> {
        var depth = 0;
        for (i in 4...t.length-1) {
            var c = t.charAt(i);
            if (c == "<" || c == "(") depth++;
            if (c == ">" || c == ")") depth--;
            if (c == "," && depth == 0) return [t.substring(4,i),t.substring(i+1,t.length-1)];
        }
        throw "Invalid map type: " + t;
    }
    public static function signature(t:String, m:String):{args:Array<String>,ret:String} {
        var p = parts(t); var k = p[0]; var v = p[1];
        return switch(m) {
            case "get": {args:[k],ret:v};
            case "set": {args:[k,v],ret:"void"};
            case "has" | "remove": {args:[k],ret:"bool"};
            case "keys": {args:[],ret:"array<"+k+">"};
            case "values": {args:[],ret:"array<"+v+">"};
            case "size": {args:[],ret:"int"};
            case "clear": {args:[],ret:"void"};
            default: null;
        };
    }
}
