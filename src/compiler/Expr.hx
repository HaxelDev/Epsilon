package compiler;

typedef SourcePosition = {
    var file:String;
    var source:String;
    var line:Int;
    var column:Int;
}

typedef Parameter = { name:String, type:String, ?defaultValue:Expr };

class CallbackType {
    public static function make(types:Array<String>, ret:String):String return "fn(" + types.join(",") + "):" + ret;
    public static function isCallback(t:String):Bool return t != null && StringTools.startsWith(t, "fn(");
    public static function split(t:String):{types:Array<String>, ret:String} {
        var depth = 0; var start = 3; var types:Array<String> = [];
        for (i in 3...t.length) {
            var c = t.charAt(i);
            if (c == ")" && depth == 0) { if (i > start) types.push(t.substring(start,i)); return {types:types, ret:t.substr(i+2)}; }
            if (c == "(" || c == "<") depth++;
            if (c == ")" || c == ">") depth--;
            if (c == "," && depth == 0) { types.push(t.substring(start,i)); start = i+1; }
        }
        throw "Invalid callback type: " + t;
    }
}

enum Expr {
    ELambda(params:Array<Parameter>, ret:String, body:Array<Statement>);
    EUpdate(target:Expr, delta:Int, prefix:Bool);
    EInt(v:Int);
    EFloat(v:Float);
    EString(v:String);
    EBool(v:Bool);
    EIdentifier(name:String);
    EBinOp(left:Expr, op:String, right:Expr);
    ECall(func:Expr, args:Array<Expr>);
    EMemberAccess(object:Expr, member:String, position:SourcePosition);
    ENew(className:String, args:Array<Expr>);
    EMap(keys:Array<Expr>, values:Array<Expr>);
    EArray(elements:Array<Expr>);
    EArrayAccess(array:Expr, index:Expr);
    EThis;
}

enum Statement {
    SVarDecl(name:String, type:String, ?value:Expr, isPublic:Bool, isStatic:Bool, isPrivate:Bool);
    SFunction(name:String, params:Array<Parameter>, retType:String, body:Array<Statement>, isPublic:Bool, isStatic:Bool, isPrivate:Bool, isOverride:Bool, typeParams:Array<String>, isExtern:Bool, nativeName:String);
    SCall(func:Expr, args:Array<Expr>);
    SClass(name:String, ?parent:String, body:Array<Statement>, typeParams:Array<String>);
    SClassInjection(name:String, body:Array<Statement>);
    SExternClass(name:String, include:String, body:Array<Statement>);
    SReturn(?expr:Expr);
    SContinue;
    SBreak;
    SBlock(stmts:Array<Statement>);
    SAssign(name:String, value:Expr);
    SAssignExpr(expr:Expr, value:Expr);
    SCompoundAssign(expr:Expr, op:String, value:Expr);
    SExpr(expr:Expr);
    SIf(condition:Expr, thenBranch:Statement, elseBranch:Statement);
    SWhile(condition:Expr, body:Statement);
    SFor(init:Statement, condition:Expr, update:Statement, body:Statement);
    SForIn(varName:String, arrayExpr:Expr, body:Statement);
    SImport(path:String);
}
