package compiler;
import compiler.Expr;
class StructJson {
    public static function target(func:Expr):Null<{mode:String,type:String}> {
        return switch(func) {
            case EMemberAccess(EIdentifier("Json"), member, _):
                var i = member.indexOf("<");
                if (i < 0 || !StringTools.endsWith(member, ">")) null;
                else { var mode = member.substr(0,i); if (mode != "load" && mode != "parse") null; else {mode:mode,type:member.substring(i+1,member.length-1)}; }
            default: null;
        };
    }
}
