package compiler;

enum Expr {
    EInt(v:Int);
    EString(v:String);
    EIdentifier(name:String);
    EBinOp(left:Expr, op:String, right:Expr);
    ECall(funcName:String, args:Array<Expr>);
}

enum Statement {
    SVarDecl(name:String, type:String, value:Expr);
    SFunction(name:String, params:Array<{name:String, type:String}>, retType:String, body:Array<Statement>);
    SCall(funcName:String, args:Array<Expr>);
    SClass(name:String, body:Array<Statement>);
    SReturn(expr:Expr);
    SBlock(stmts:Array<Statement>);
}
