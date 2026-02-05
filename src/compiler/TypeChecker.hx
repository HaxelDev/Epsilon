package compiler;

import compiler.Expr;

class TypeChecker {
    var currentClass:String = null;
    var currentFunction:String = null;

    var locals:Map<String, String> = new Map();
    var globals:Map<String, String> = new Map();
    var classMembers:Map<String, Map<String, String>> = new Map();
    var builtIns:Map<String, String> = ["println" => "void"];

    public function new() {}

    public function check(ast:Array<Statement>) {
        for (stmt in ast) {
            checkStatement(stmt);
        }
    }

    function checkStatement(stmt:Statement) {
        switch (stmt) {
            case SClass(name, body):
                currentClass = name;
                classMembers.set(name, new Map());
                for (s in body) {
                    checkStatement(s);
                }
                currentClass = null;
            case SFunction(name, params, retType, body, _, _, _):
                currentFunction = name;
                locals = new Map();
                for (param in params) {
                    locals.set(param.name, param.type);
                }
                for (s in body) {
                    checkStatement(s);
                }
                currentFunction = null;
            case SVarDecl(name, type, value, _, _, _):
                var inferredType = type;
                if (value != null) {
                    var valueType = checkExpr(value);
                    if (type != null) {
                        if (valueType != type && type != "dyn") {
                            new CompilerError(
                                'Cannot assign ${valueType} to ${type}',
                                null, -1, -1, currentClass, currentFunction
                            ).report();
                        }
                    } else {
                        inferredType = valueType;
                    }
                }
                if (currentFunction != null) {
                    locals.set(name, inferredType != null ? inferredType : "unknown");
                } else if (currentClass != null) {
                    var members = classMembers.get(currentClass);
                    if (members != null) {
                        members.set(name, inferredType != null ? inferredType : "unknown");
                    }
                    globals.set(currentClass + "." + name, inferredType != null ? inferredType : "unknown");
                }
            case SAssign(name, value):
                var valueType = checkExpr(value);
                var varType = if (locals.exists(name)) locals.get(name) else globals.get(currentClass + "." + name);
                if (varType != null && valueType != varType) {
                    new CompilerError(
                        'Cannot assign ${valueType} to ${varType}',
                        null, -1, -1, currentClass, currentFunction
                    ).report();
                }
            case SAssignExpr(expr, value):
                var valueType = checkExpr(value);
                switch (expr) {
                    case EIdentifier(name):
                        var varType = if (locals.exists(name)) locals.get(name) else globals.get(currentClass + "." + name);
                        if (varType != null && valueType != varType && varType != "dyn") {
                            new CompilerError(
                                'Cannot assign ${valueType} to ${varType}',
                                null, -1, -1, currentClass, currentFunction
                            ).report();
                        }
                    default:
                }
            case SReturn(expr):
                if (expr != null) {
                    checkExpr(expr);
                }
            case SBlock(stmts):
                for (s in stmts) {
                    checkStatement(s);
                }
            case SIf(condition, thenBranch, elseBranch):
                var condType = checkExpr(condition);
                if (condType != "bool") {
                    new CompilerError(
                        'If condition must be bool, got ${condType}',
                        null, -1, -1, currentClass, currentFunction
                    ).report();
                }
                checkStatement(thenBranch);
                if (elseBranch != null) {
                    checkStatement(elseBranch);
                }
            case SWhile(condition, body):
                var condType = checkExpr(condition);
                if (condType != "bool") {
                    new CompilerError(
                        'While condition must be bool, got ${condType}',
                        null, -1, -1, currentClass, currentFunction
                    ).report();
                }
                checkStatement(body);
            case SCall(func, args):
                checkExpr(func);
                for (arg in args) {
                    checkExpr(arg);
                }
            default:
        }
    }

    function checkExpr(expr:Expr):String {
        return switch (expr) {
            case EInt(_): "int";
            case EFloat(_): "float";
            case EString(_): "str";
            case EBool(_): "bool";
            case EIdentifier(name):
                if (locals.exists(name)) {
                    locals.get(name);
                } else if (globals.exists(name)) {
                    globals.get(name);
                } else {
                    var globalKey = currentClass + "." + name;
                    if (globals.exists(globalKey)) {
                        globals.get(globalKey);
                    } else if (builtIns.exists(name)) {
                        builtIns.get(name);
                    } else {
                        new CompilerError(
                            'Undefined variable ${name}',
                            null, -1, -1, currentClass, currentFunction
                        ).report();
                        "unknown";
                    }
                }
            case EBinOp(left, op, right):
                var leftType = checkExpr(left);
                var rightType = checkExpr(right);
                if (leftType != rightType && leftType != "dyn" && rightType != "dyn") {
                    new CompilerError(
                        'Type mismatch in binary operation: ${leftType} ${op} ${rightType}',
                        null, -1, -1, currentClass, currentFunction
                    ).report();
                }
                if (op == "+" || op == "-" || op == "*" || op == "/") {
                    if (leftType == "int" || leftType == "float" || leftType == "dyn") {
                        leftType;
                    } else {
                        new CompilerError(
                            'Invalid operation ${op} on type ${leftType}',
                            null, -1, -1, currentClass, currentFunction
                        ).report();
                        "unknown";
                    }
                } else if (op == "<" || op == ">" || op == "<=" || op == ">=" || op == "==" || op == "!=") {
                    "bool";
                } else {
                    "unknown";
                }
            case ECall(func, args):
                checkExpr(func);
                for (arg in args) {
                    checkExpr(arg);
                }
                "void";
            case EMemberAccess(obj, member):
                var objType = checkExpr(obj);
                if (classMembers.exists(objType)) {
                    var members = classMembers.get(objType);
                    if (members.exists(member)) {
                        return members.get(member);
                    }
                }
                "unknown";
            case ENew(className, args):
                for (arg in args) {
                    checkExpr(arg);
                }
                className;
            case EThis:
                currentClass;
        }
    }
}
