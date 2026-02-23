package compiler;

enum Expr {
    EInt(v:Int);
    EFloat(v:Float);
    EString(v:String);
    EBool(v:Bool);
    EIdentifier(name:String);
    EBinOp(left:Expr, op:String, right:Expr);
    ECall(func:Expr, args:Array<Expr>);
    EMemberAccess(object:Expr, member:String);
    ENew(className:String, args:Array<Expr>);
    EArray(elements:Array<Expr>);
    EArrayAccess(array:Expr, index:Expr);
    EThis;
}

enum Statement {
    SVarDecl(name:String, type:String, ?value:Expr, isPublic:Bool, isStatic:Bool, isPrivate:Bool);
    SFunction(name:String, params:Array<{name:String, type:String}>, retType:String, body:Array<Statement>, isPublic:Bool, isStatic:Bool, isPrivate:Bool, isOverride:Bool, typeParams:Array<String>);
    SCall(func:Expr, args:Array<Expr>);
    SClass(name:String, ?parent:String, body:Array<Statement>, typeParams:Array<String>);
    SReturn(?expr:Expr);
    SBlock(stmts:Array<Statement>);
    SAssign(name:String, value:Expr);
    SAssignExpr(expr:Expr, value:Expr);
    SIf(condition:Expr, thenBranch:Statement, elseBranch:Statement);
    SWhile(condition:Expr, body:Statement);
}
