package compiler;

import compiler.Expr.Statement;

// Keep source positions outside the AST to preserve existing enum patterns.
class DebugSource {
    static var entries:Array<{stmt:Statement, file:String, line:Int}> = [];
    public static function record(stmt:Statement, file:String, line:Int):Void {
        switch (stmt) {
            case SBreak | SContinue: return; // nullary enum values share identity
            default:
        }
        entries.push({stmt:stmt, file:file, line:line});
    }
    public static function lookup(stmt:Statement):Null<{file:String,line:Int}> {
        for (entry in entries) if (entry.stmt == stmt)
            return {file:entry.file,line:entry.line};
        return null;
    }
    public static function clear():Void entries = [];
}
