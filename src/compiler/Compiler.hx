package compiler;

import core.ByteCode;
import core.OpCode;
import compiler.Expr;
import compiler.TypeChecker;
import haxe.io.BytesOutput;

class Compiler {
    public var output:BytesOutput;

    var functions:Map<String, Int>;
    var functionLocals:Map<String, Int>;
    var functionModifiers:Map<String, {isPublic:Bool, isStatic:Bool, isPrivate:Bool, className:String}>;
    var variableModifiers:Map<String, {isPublic:Bool, isStatic:Bool, isPrivate:Bool, className:String, value:Expr}>;

    var jumpPatches:Array<{ pos:Int, target:Int }>;
    var callPatches:Array<{ pos:Int, name:String, ?argCount:Int }>;

    var currentClass:String = null;
    var currentFunction:String = null;
    var currentFunctionIsStatic:Bool = false;
    var currentFunctionIsPrivate:Bool = false;

    var locals:Map<String, Int>;
    var nextLocal:Int = 0;

    var mainFuncAddr:Int = -1;

    public function new() {
        output = new BytesOutput();
        functions = new Map();
        functionLocals = new Map();

        functionModifiers = new Map();
        variableModifiers = new Map();

        jumpPatches = [];
        callPatches = [];
    }

    public function compile(ast:Array<Statement>):ByteCode {
        var typeChecker = new TypeChecker();
        typeChecker.check(ast);

        predeclareFunctions(ast);

        for (stmt in ast) {
            switch (stmt) {
                case SClass(name, body):
                    compileClass(name, body);
                default:
            }
        }

        currentClass = null;
        currentFunction = null;
        for (key in variableModifiers.keys()) {
            var varMods = variableModifiers.get(key);
            if (varMods.value != null) {
                genExpr(varMods.value);
                var b = haxe.io.Bytes.ofString(key);
                output.writeByte(OpCode.STORE_GLOBAL);
                output.writeInt32(b.length);
                output.write(b);
            }
        }

        if (mainFuncAddr == -1) {
            new CompilerError(
                "No main():Void function found",
                null, -1, -1
            ).report();
        }

        output.writeByte(OpCode.CALL);
        output.writeInt32(mainFuncAddr);
        output.writeByte(functionLocals.get("main"));

        output.writeByte(OpCode.HALT);

        patchJumps();
        patchCalls();

        return new ByteCode(output.getBytes());
    }

    function compileClass(name:String, body:Array<Statement>) {
        currentClass = name;

        var constructor:Statement = null;
        for (s in body) {
            switch (s) {
                case SFunction("new", params, _, body, _, _, _):
                    constructor = s;
                default:
            }
        }

        output.writeByte(OpCode.JMP);
        var jmpPos = output.length;
        output.writeInt32(0);

        var addr = output.length;
        functions.set(name, addr);
        currentFunction = name;
        currentFunctionIsStatic = false;
        currentFunctionIsPrivate = false;

        locals = new Map();
        nextLocal = 0;

        if (constructor != null) {
            switch (constructor) {
                case SFunction(_, params, _, _, _, _, _):
                    for (param in params) {
                        locals.set(param.name, nextLocal++);
                    }
                default:
            }
        }

        if (constructor != null) {
            switch (constructor) {
                case SFunction(_, _, _, body, _, _, _):
                    for (s in body) {
                        genStatement(s);
                    }
                default:
            }
        }

        output.writeByte(OpCode.RET);

        functionLocals.set(name, nextLocal);
        jumpPatches.push({ pos: jmpPos, target: output.length });

        for (s in body) {
            switch (s) {
                case SFunction(fname, _, ret, _, isPublic, isStatic, isPrivate):
                    if (fname == "main") {
                        if (ret != "void") {
                            new CompilerError(
                                "Function main() must return Void",
                                null, -1, -1, currentClass, fname
                            ).report();
                        }
                        if (!isStatic) {
                            new CompilerError(
                                "Function main() must be static",
                                null, -1, -1, currentClass, fname
                            ).report();
                        }
                    }
                    if (fname != "new") {
                        genStatement(s);
                    }
                case SVarDecl(name, type, value, isPublic, isStatic, isPrivate):
                    variableModifiers.set(currentClass + "." + name, {isPublic: isPublic, isStatic: isStatic, isPrivate: isPrivate, className: currentClass, value: value});
                default:
            }
        }
    }

    function predeclareFunctions(ast:Array<Statement>) {
        for (stmt in ast) {
            switch (stmt) {
                case SClass(className, body):
                    currentClass = className;
                    if (!functions.exists(className))
                        functions.set(className, -1);
                    functionModifiers.set(className, {isPublic: true, isStatic: false, isPrivate: false, className: currentClass});
                    for (s in body) {
                        switch (s) {
                            case SFunction(name, _, _, _, isPublic, isStatic, isPrivate):
                                if (!functions.exists(name))
                                    functions.set(name, -1);
                                functionModifiers.set(name, {isPublic: isPublic, isStatic: isStatic, isPrivate: isPrivate, className: currentClass});
                            case SVarDecl(name, type, value, isPublic, isStatic, isPrivate):
                                variableModifiers.set(currentClass + "." + name, {isPublic: isPublic, isStatic: isStatic, isPrivate: isPrivate, className: currentClass, value: value});
                            default:
                        }
                    }
                default:
            }
        }
        currentClass = null;
    }

    function genStatement(stmt:Statement) {
        switch (stmt) {
            case SFunction(name, params, _, body, isPublic, isStatic, isPrivate):
                functionModifiers.set(name, {isPublic: isPublic, isStatic: isStatic, isPrivate: isPrivate, className: currentClass});

                output.writeByte(OpCode.JMP);
                var jmpPos = output.length;
                output.writeInt32(0);

                var addr = output.length;
                functions.set(name, addr);
                currentFunction = name;
                currentFunctionIsStatic = isStatic;
                currentFunctionIsPrivate = isPrivate;

                locals = new Map();
                nextLocal = 0;

                for (param in params) {
                    locals.set(param.name, nextLocal++);
                }

                if (name == "main")
                    mainFuncAddr = addr;

                for (s in body)
                    genStatement(s);

                output.writeByte(OpCode.RET);

                functionLocals.set(name, nextLocal);
                jumpPatches.push({ pos: jmpPos, target: output.length });
            case SVarDecl(name, _, value, isPublic, isStatic, isPrivate):
                genExpr(value);

                if (!locals.exists(name))
                    locals.set(name, nextLocal++);

                output.writeByte(OpCode.STORE);
                output.writeByte(locals.get(name));
            case SAssign(name, value):
                genExpr(value);

                if (locals.exists(name)) {
                    output.writeByte(OpCode.STORE);
                    output.writeByte(locals.get(name));
                } else {
                    var fullKey = currentClass + "." + name;
                    if (variableModifiers.exists(fullKey)) {
                        var varMods = variableModifiers.get(fullKey);
                        if (varMods.className == currentClass) {
                            var b = haxe.io.Bytes.ofString(fullKey);
                            output.writeByte(OpCode.STORE_GLOBAL);
                            output.writeInt32(b.length);
                            output.write(b);
                        }
                    }
                }
            case SAssignExpr(expr, value):
                genExpr(value);
                switch (expr) {
                    case EIdentifier(name):
                        if (locals.exists(name)) {
                            output.writeByte(OpCode.STORE);
                            output.writeByte(locals.get(name));
                        } else {
                            var fullKey = currentClass + "." + name;
                            if (variableModifiers.exists(fullKey)) {
                                var b = haxe.io.Bytes.ofString(fullKey);
                                output.writeByte(OpCode.STORE_GLOBAL);
                                output.writeInt32(b.length);
                                output.write(b);
                            } else {
                                new CompilerError('Undefined variable ${name}', null, -1, -1, currentClass, currentFunction).report();
                            }
                        }
                    case EMemberAccess(EThis, member):
                        var fullKey = currentClass + "." + member;
                        if (variableModifiers.exists(fullKey)) {
                            var b = haxe.io.Bytes.ofString(fullKey);
                            output.writeByte(OpCode.STORE_GLOBAL);
                            output.writeInt32(b.length);
                            output.write(b);
                        } else {
                            new CompilerError('Undefined field ${member}', null, -1, -1, currentClass, currentFunction).report();
                        }
                    default:
                        new CompilerError("Assignment to complex expressions not supported yet", null, -1, -1, currentClass, currentFunction).report();
                }
            case SCall(func, args):
                switch(func) {
                    case EIdentifier(name):
                        if (name == "println" && args.length == 1) {
                            genExpr(args[0]);
                            output.writeByte(OpCode.PRINT);
                            return;
                        }
                        if (!functions.exists(name)) {
                            var s = closestFunction(name);
                            var msg = 'Undefined function ${name}()';
                            if (s != null) msg += ', did you mean ${s}()?';
                            new CompilerError(msg, null, -1, -1, currentClass, currentFunction).report();
                        }
                        for (a in args) genExpr(a);
                        if (args.length > 0) {
                            output.writeByte(OpCode.CALL_ARGS);
                            var pos = output.length; output.writeInt32(0); output.writeByte(0); output.writeByte(args.length);
                            callPatches.push({pos:pos, name:name, argCount:args.length});
                        } else {
                            output.writeByte(OpCode.CALL);
                            var pos = output.length; output.writeInt32(0); output.writeByte(0);
                            callPatches.push({pos:pos, name:name});
                        }
                        return;
                    case EMemberAccess(obj, member):
                        var className:String = "";
                        switch (obj) {
                            case EIdentifier(n): className = n;
                            default: new CompilerError("Complex member access", null, -1, -1, currentClass, currentFunction).report();
                        }
                        if (functionModifiers.exists(member) && functionModifiers.get(member).className == className) {
                            // class method
                            var mods = functionModifiers.get(member);
                            if (mods.isPrivate && currentClass != className) {
                                new CompilerError(
                                    'Cannot access private function ${member} of class ${className}',
                                    null, -1, -1, currentClass, currentFunction
                                ).report();
                            }
                            for (a in args) genExpr(a);
                            if (args.length > 0) {
                                output.writeByte(OpCode.CALL_ARGS);
                                var pos = output.length; output.writeInt32(0); output.writeByte(0); output.writeByte(args.length);
                                callPatches.push({pos:pos, name:member, argCount:args.length});
                            } else {
                                output.writeByte(OpCode.CALL);
                                var pos = output.length; output.writeInt32(0); output.writeByte(0);
                                callPatches.push({pos:pos, name:member});
                            }
                        } else {
                            // dll or error
                            genExpr(obj);
                            var b = haxe.io.Bytes.ofString(member);
                            output.writeByte(OpCode.PUSH_STRING);
                            output.writeInt32(b.length);
                            output.write(b);
                            for (a in args) genExpr(a);
                            output.writeByte(OpCode.CALL_MEMBER);
                            output.writeByte(args.length);
                        }
                        return;
                    default:
                        new CompilerError("Invalid function call", null, -1, -1, currentClass, currentFunction).report();
                }
            case SReturn(expr):
                if (expr == null) {
                    output.writeByte(OpCode.RET);
                } else {
                    genExpr(expr);
                    output.writeByte(OpCode.RETVAL);
                }
            case SBlock(stmts):
                for (s in stmts) genStatement(s);
            case SIf(condition, thenBranch, elseBranch):
                genExpr(condition);
                output.writeByte(OpCode.JMP_IF_FALSE);
                var falseJmpPos = output.length;
                output.writeInt32(0);

                genStatement(thenBranch);

                if (elseBranch != null) {
                    output.writeByte(OpCode.JMP);
                    var endJmpPos = output.length;
                    output.writeInt32(0);

                    jumpPatches.push({ pos: falseJmpPos, target: output.length });
                    genStatement(elseBranch);
                    jumpPatches.push({ pos: endJmpPos, target: output.length });
                } else {
                    jumpPatches.push({ pos: falseJmpPos, target: output.length });
                }
            case SWhile(condition, body):
                var loopStart = output.length;
                genExpr(condition);
                output.writeByte(OpCode.JMP_IF_FALSE);
                var exitJmpPos = output.length;
                output.writeInt32(0);

                genStatement(body);

                output.writeByte(OpCode.JMP);
                output.writeInt32(loopStart);

                jumpPatches.push({ pos: exitJmpPos, target: output.length });
            default:
        }
    }

    function genExpr(expr:Expr) {
        switch (expr) {
            case EInt(v):
                output.writeByte(OpCode.PUSH_INT);
                output.writeInt32(v);
            case EFloat(v):
                output.writeByte(OpCode.PUSH_FLOAT);
                output.writeDouble(v);
            case EString(s):
                var b = haxe.io.Bytes.ofString(s);
                output.writeByte(OpCode.PUSH_STRING);
                output.writeInt32(b.length);
                output.write(b);
            case EBool(v):
                output.writeByte(OpCode.PUSH_BOOL);
                output.writeByte(v ? 1 : 0);
            case EIdentifier(name):
                if (!locals.exists(name)) {
                    var fullKey = currentClass + "." + name;
                    if (variableModifiers.exists(fullKey)) {
                        var varMods = variableModifiers.get(fullKey);
                        if (varMods.className == currentClass) {
                            var b = haxe.io.Bytes.ofString(fullKey);
                            output.writeByte(OpCode.LOAD_GLOBAL);
                            output.writeInt32(b.length);
                            output.write(b);
                            return;
                        }
                    }
                    if (functions.exists(name)) {
                        return;
                    }
                    var s = closestVar(name);
                    var msg = 'Undefined variable ${name}';
                    if (s != null) msg += ', did you mean ${s}?';
                    new CompilerError(msg, null, -1, -1, currentClass, currentFunction).report();
                }
                output.writeByte(OpCode.LOAD);
                output.writeByte(locals.get(name));
            case EBinOp(l, op, r):
                genExpr(l);
                genExpr(r);
                if (op == "+") output.writeByte(OpCode.ADD);
                else if (op == "-") output.writeByte(OpCode.SUB);
                else if (op == "*") output.writeByte(OpCode.MUL);
                else if (op == "/") output.writeByte(OpCode.DIV);
                else if (op == "<") output.writeByte(OpCode.LT);
                else if (op == ">") output.writeByte(OpCode.GT);
                else if (op == "<=") output.writeByte(OpCode.LE);
                else if (op == ">=") output.writeByte(OpCode.GE);
                else if (op == "==") output.writeByte(OpCode.EQ);
                else if (op == "!=") output.writeByte(OpCode.NE);
            case ECall(func, args):
                switch (func) {
                    case EIdentifier(fname):
                        genStatement(SCall(EIdentifier(fname), args));
                    case EMemberAccess(obj, member):
                        var className = switch (obj) {
                            case EIdentifier(n): n;
                            default: new CompilerError("Complex member access not supported yet", null, -1, -1, currentClass, currentFunction).report(); "";
                        };
                        if (functionModifiers.exists(member) && functionModifiers.get(member).className == className) {
                            var funcMods = functionModifiers.get(member);
                            if (funcMods.isPrivate && currentClass != className) {
                                new CompilerError(
                                    'Cannot access private function ${member} of class ${className}',
                                    null, -1, -1, currentClass, currentFunction
                                ).report();
                            }
                            if (!funcMods.isStatic) {
                                new CompilerError(
                                    'Cannot call non-static function ${member} of class ${className} without instance',
                                    null, -1, -1, currentClass, currentFunction
                                ).report();
                            }
                            for (a in args) genExpr(a);
                            if (args.length > 0) {
                                output.writeByte(OpCode.CALL_ARGS);
                                var callPos = output.length;
                                output.writeInt32(0);
                                output.writeByte(0);
                                output.writeByte(args.length);
                                callPatches.push({ pos: callPos, name: member, argCount: args.length });
                            } else {
                                output.writeByte(OpCode.CALL);
                                var callPos = output.length;
                                output.writeInt32(0);
                                output.writeByte(0);
                                callPatches.push({ pos: callPos, name: member });
                            }
                        } else {
                            genStatement(SCall(EIdentifier(member), args));
                        }
                    default:
                        new CompilerError("Invalid function call", null, -1, -1, currentClass, currentFunction).report();
                }
            case EMemberAccess(obj, member):
                switch (obj) {
                    case EThis:
                        var fullKey = currentClass + "." + member;
                        if (variableModifiers.exists(fullKey)) {
                            var b = haxe.io.Bytes.ofString(fullKey);
                            output.writeByte(OpCode.LOAD_GLOBAL);
                            output.writeInt32(b.length);
                            output.write(b);
                            return;
                        } else {
                            new CompilerError('Undefined field ${member}', null, -1, -1, currentClass, currentFunction).report();
                        }
                    case EIdentifier(n):
                        var className = n;
                        var fullKey = className + "." + member;
                        if (variableModifiers.exists(fullKey)) {
                            var varMods = variableModifiers.get(fullKey);
                            if (varMods.className == className) {
                                if (varMods.isPrivate && currentClass != className) {
                                    new CompilerError(
                                        'Cannot access private variable ${member} of class ${className}',
                                        null, -1, -1, currentClass, currentFunction
                                    ).report();
                                }
                                genExpr(varMods.value);
                                return;
                            }
                        }
                        if (functionModifiers.exists(member)) {
                            var funcMods = functionModifiers.get(member);
                            if (funcMods.className == className) {
                                if (funcMods.isPrivate && currentClass != className) {
                                    new CompilerError(
                                        'Cannot access private function ${member} of class ${className}',
                                        null, -1, -1, currentClass, currentFunction
                                    ).report();
                                }
                                if (funcMods.isStatic) {
                                    return;
                                } else {
                                    new CompilerError('Non-static functions cannot be accessed via class', null, -1, -1, currentClass, currentFunction).report();
                                }
                            }
                        }
                        new CompilerError('Cannot access member ${member} of class ${className}', null, -1, -1, currentClass, currentFunction).report();
                    default:
                        new CompilerError("Complex member access not supported yet", null, -1, -1, currentClass, currentFunction).report();
                }
            case ENew(className, args):
                if (!functions.exists(className)) {
                    new CompilerError('Undefined class ${className}', null, -1, -1, currentClass, currentFunction).report();
                }
                for (a in args) genExpr(a);
                if (args.length > 0) {
                    output.writeByte(OpCode.CALL_ARGS);
                    var callPos = output.length;
                    output.writeInt32(0);
                    output.writeByte(0);
                    output.writeByte(args.length);
                    callPatches.push({ pos: callPos, name: className, argCount: args.length });
                } else {
                    output.writeByte(OpCode.CALL);
                    var callPos = output.length;
                    output.writeInt32(0);
                    output.writeByte(0);
                    callPatches.push({ pos: callPos, name: className });
                }
            case EThis:
                // new CompilerError("EThis not implemented yet", null, -1, -1, currentClass, currentFunction).report();
        }
    }

    function patchJumps() {
        var bytes = output.getBytes();
        for (p in jumpPatches)
            bytes.setInt32(p.pos, p.target);
    }

    function patchCalls() {
        var bytes = output.getBytes();
        for (p in callPatches) {
            if (!functions.exists(p.name))
                new CompilerError(
                    'Undefined function ${p.name}()',
                    null, -1, -1, currentClass, currentFunction
                ).report();

            bytes.setInt32(p.pos, functions.get(p.name));
            bytes.set(p.pos + 4, functionLocals.get(p.name));
        }
    }

    function closestVar(name:String):String {
        var best:String = null;
        var score = 999;
        for (k in locals.keys()) {
            var d = levenshtein(k, name);
            if (d < score && d <= 2) {
                score = d;
                best = k;
            }
        }
        return best;
    }

    function closestFunction(name:String):String {
        var best:String = null;
        var score = 999;
        for (k in functions.keys()) {
            var d = levenshtein(k, name);
            if (d < score && d <= 2) {
                score = d;
                best = k;
            }
        }
        return best;
    }

    static function levenshtein(a:String, b:String):Int {
        var la = a.length, lb = b.length;
        if (la == 0) return lb;
        if (lb == 0) return la;

        var prev = [for (i in 0...lb + 1) i];
        var curr = new Array<Int>();

        for (i in 1...la + 1) {
            curr[0] = i;
            for (j in 1...lb + 1) {
                var cost = a.charAt(i - 1) == b.charAt(j - 1) ? 0 : 1;
                curr[j] = Std.int(Math.min(
                    Math.min(curr[j - 1] + 1, prev[j] + 1),
                    prev[j - 1] + cost
                ));
            }
            var t = prev; prev = curr; curr = t;
        }
        return prev[lb];
    }
}
