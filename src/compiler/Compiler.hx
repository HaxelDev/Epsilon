package compiler;

import core.ByteCode;
import core.OpCode;
import compiler.Expr;
import compiler.TypeChecker;
import compiler.CompilerError;
import haxe.io.BytesOutput;

using StringTools;

class Compiler {
    public var output:BytesOutput;

    var functions:Map<String, Int>;
    var functionLocals:Map<String, Int>;
    var functionModifiers:Map<String, {isPublic:Bool, isStatic:Bool, isPrivate:Bool, className:String}>;
    var functionReturnTypes:Map<String, String> = new Map();
    var variableModifiers:Map<String, {isPublic:Bool, isStatic:Bool, isPrivate:Bool, className:String, value:Expr, type:String}>;
    var classParents:Map<String, String> = new Map();

    var jumpPatches:Array<{ pos:Int, target:Int }>;
    var callPatches:Array<{ pos:Int, name:String, ?argCount:Int }>;

    var currentClass:String = null;
    var currentFunction:String = null;
    var currentFunctionIsStatic:Bool = false;
    var currentFunctionIsPrivate:Bool = false;

    var locals:Map<String, Int>;
    var localTypes:Map<String, String>;
    var nextLocal:Int = 0;

    var mainFuncAddr:Int = -1;
    var mainClassName:String = null;
    var foundMainClass:Bool = false;

    public function new() {
        output = new BytesOutput();
        functions = new Map();
        functionLocals = new Map();

        functionModifiers = new Map();
        variableModifiers = new Map();

        jumpPatches = [];
        callPatches = [];

        locals = new Map();
        localTypes = new Map();
    }

    public function compile(ast:Array<Statement>, ?mainClass:String):ByteCode {
        this.mainClassName = mainClass;

        var typeChecker = new TypeChecker();
        typeChecker.check(ast);

        predeclareFunctions(ast);

        for (stmt in ast) {
            switch (stmt) {
                case SClass(name, parent, body, typeParams):
                    compileClass(name, parent, body, typeParams);
                default:
            }
        }

        currentClass = null;
        currentFunction = null;

        for (className in classParents.keys()) {
            var parent = classParents.get(className);
            if (parent != null) {
                var pb = haxe.io.Bytes.ofString(parent);
                output.writeByte(OpCode.PUSH_STRING);
                output.writeInt32(pb.length);
                output.write(pb);
                var kb = haxe.io.Bytes.ofString(className + ".__parent__");
                output.writeByte(OpCode.STORE_GLOBAL);
                output.writeInt32(kb.length);
                output.write(kb);
            }
        }

        for (key in variableModifiers.keys()) {
            var varMods = variableModifiers.get(key);
            if (varMods.value != null && varMods.className == null) {
                genExpr(varMods.value);
                var b = haxe.io.Bytes.ofString(key);
                output.writeByte(OpCode.STORE_GLOBAL);
                output.writeInt32(b.length);
                output.write(b);
            }
        }

        for (fkey in functions.keys()) {
            var addr = functions.get(fkey);
            var localsCnt = functionLocals.exists(fkey) ? functionLocals.get(fkey) : 0;

            output.writeByte(OpCode.PUSH_INT);
            output.writeInt32(addr);
            var addrKey = haxe.io.Bytes.ofString(fkey + ".__addr__");
            output.writeByte(OpCode.STORE_GLOBAL);
            output.writeInt32(addrKey.length);
            output.write(addrKey);

            output.writeByte(OpCode.PUSH_INT);
            output.writeInt32(localsCnt);
            var localsKey = haxe.io.Bytes.ofString(fkey + ".__locals__");
            output.writeByte(OpCode.STORE_GLOBAL);
            output.writeInt32(localsKey.length);
            output.write(localsKey);
        }

        if (mainFuncAddr == -1) {
            if (mainClassName != null) {
                new CompilerError(
                    'No main():void function found in class $mainClassName',
                    null, -1, -1
                ).report();
            } else {
                new CompilerError(
                    "No main():void function found (mainFuncAddr still -1)",
                    null, -1, -1
                ).report();
            }
        }

        output.writeByte(OpCode.CALL);
        output.writeInt32(mainFuncAddr);

        var mainLocals = 0;
        if (functionLocals.exists("main")) {
            mainLocals = functionLocals.get("main");
        }
        output.writeByte(mainLocals);

        output.writeByte(OpCode.HALT);

        patchJumps();
        var patchedOutput = patchCalls();

        return new ByteCode(patchedOutput.getBytes());
    }

    function compileClass(name:String, parent:Null<String>, body:Array<Statement>, typeParams:Array<String>) {
        if (name == null || name == "") {
            new CompilerError("Class without name", null, -1, -1).report();
        }
        currentClass = name;

        var constructor:Statement = null;
        for (s in body) {
            switch (s) {
                case SFunction("new", _, _, _, _, _, _, _, _):
                    constructor = s;
                default:
            }
        }

        output.writeByte(OpCode.JMP);
        var jmpPos = output.length;
        output.writeInt32(0);

        var addr = output.length;
        functions.set(currentClass, addr);
        currentFunction = "new";
        currentFunctionIsStatic = false;
        currentFunctionIsPrivate = false;

        locals = new Map();
        nextLocal = 1;

        if (constructor != null) {
            switch (constructor) {
                case SFunction(_, params, _, _, _, _, _, _, _):
                    for (param in params) {
                        if (param.name == null || param.name == "") {
                            new CompilerError(
                                "Constructor parameter without name in class " + currentClass,
                                null, -1, -1, currentClass, "new"
                            ).report();
                        }
                        locals.set(param.name, nextLocal++);
                    }
                default:
            }
        }

        output.writeByte(OpCode.PUSH_OBJECT);
        output.writeByte(OpCode.STORE);
        output.writeByte(0);
        locals.set("this", 0);

        var classChain = [];
        var c = currentClass;
        while (c != null) {
            classChain.push(c);
            c = classParents.get(c);
        }
        classChain.reverse();

        for (c in classChain) {
            for (key in variableModifiers.keys()) {
                var varMods = variableModifiers.get(key);
                if (varMods.className == c && varMods.value != null && !varMods.isStatic && !varMods.isPrivate) {
                    var fieldName = key.split(".").pop();
                    if (fieldName == null || fieldName == "") {
                        new CompilerError(
                            "Class field without name in class " + c,
                            null, -1, -1, c, null
                        ).report();
                    }

                    output.writeByte(OpCode.LOAD);
                    output.writeByte(0);

                    var b = haxe.io.Bytes.ofString(fieldName);
                    output.writeByte(OpCode.PUSH_STRING);
                    output.writeInt32(b.length);
                    output.write(b);

                    genExpr(varMods.value);

                    output.writeByte(OpCode.STORE_FIELD);
                }
            }
        }

        if (constructor != null) {
            switch (constructor) {
                case SFunction(_, _, _, ctorBody, _, _, _, _, _):
                    for (s in ctorBody) genStatement(s);
                default:
            }
        }

        output.writeByte(OpCode.LOAD);
        output.writeByte(0);
        var b = haxe.io.Bytes.ofString("__class__");
        output.writeByte(OpCode.PUSH_STRING);
        output.writeInt32(b.length);
        output.write(b);
        b = haxe.io.Bytes.ofString(currentClass);
        output.writeByte(OpCode.PUSH_STRING);
        output.writeInt32(b.length);
        output.write(b);
        output.writeByte(OpCode.STORE_FIELD);

        output.writeByte(OpCode.LOAD);
        output.writeByte(0);
        output.writeByte(OpCode.RETVAL);

        functionLocals.set(currentClass, nextLocal);
        jumpPatches.push({ pos: jmpPos, target: output.length });

        for (s in body) {
            switch (s) {
                case SFunction(fname, _, ret, _, isPublic, isStatic, isPrivate, _, _):
                    if (fname == "main") {
                        if (ret != "void")
                            new CompilerError(
                                "Function main() must return Void",
                                null, -1, -1, currentClass, fname
                            ).report();
                        if (!isStatic)
                            new CompilerError(
                                "Function main() must be static",
                                null, -1, -1, currentClass, fname
                            ).report();
                    }
                    if (fname != "new") {
                        genStatement(s);
                    }
                case SVarDecl(vname, type, value, isPublic, isStatic, isPrivate):
                    variableModifiers.set(
                        currentClass + "." + vname,
                        {
                            isPublic: isPublic,
                            isStatic: isStatic,
                            isPrivate: isPrivate,
                            className: currentClass,
                            value: value,
                            type: type
                        }
                    );
                default:
            }
        }

        currentClass = null;
    }

    function predeclareFunctions(ast:Array<Statement>) {
        for (stmt in ast) {
            switch (stmt) {
                case SClass(className, parent, body, typeParams):
                    currentClass = className;
                    if (parent != null) {
                        classParents.set(className, parent);
                    }
                    if (!functions.exists(className))
                        functions.set(className, -1);
                    functionModifiers.set(className, {isPublic: true, isStatic: false, isPrivate: false, className: currentClass});
                    for (s in body) {
                        switch (s) {
                            case SFunction(name, _, _, _, isPublic, isStatic, isPrivate, _):
                                var funcName = (name == "new") ? currentClass : (name == "main") ? "main" : currentClass + "." + name;
                                if (!functions.exists(funcName))
                                    functions.set(funcName, -1);
                                functionModifiers.set(funcName, {isPublic: isPublic, isStatic: isStatic, isPrivate: isPrivate, className: currentClass});
                            case SVarDecl(name, type, value, isPublic, isStatic, isPrivate):
                                variableModifiers.set(currentClass + "." + name, {isPublic: isPublic, isStatic: isStatic, isPrivate: isPrivate, className: currentClass, value: value, type: type});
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
            case SFunction(name, params, _, body, isPublic, isStatic, isPrivate, _):
                if (name == null || name == "") {
                    new CompilerError(
                        "Function without name in class " + currentClass,
                        null, -1, -1, currentClass, null
                    ).report();
                }

                functionModifiers.set(name, {isPublic: isPublic, isStatic: isStatic, isPrivate: isPrivate, className: currentClass});

                output.writeByte(OpCode.JMP);
                var jmpPos = output.length;
                output.writeInt32(0);

                var addr = output.length;
                var funcKey:String = null;
                if (name == "new") {
                    funcKey = currentClass;
                    functions.set(funcKey, addr);
                } else {
                    funcKey = (currentClass != null ? currentClass + "." + name : name);
                    functions.set(funcKey, addr);
                }
                currentFunction = name;
                currentFunctionIsStatic = isStatic;
                currentFunctionIsPrivate = isPrivate;

                locals = new Map();
                localTypes = new Map();
                var startLocal = (currentClass != null && !isStatic) ? 1 : 0;
                nextLocal = startLocal;

                for (param in params) {
                    if (param.name == null || param.name == "") {
                        new CompilerError(
                            "Function parameter without name in function " + name,
                            null, -1, -1, currentClass, name
                        ).report();
                    }
                    locals.set(param.name, nextLocal++);
                    localTypes.set(param.name, param.type);
                }

                if (currentClass != null && !isStatic) {
                    locals.set("this", 0);
                }

                if (name == "main") {
                    if (mainClassName != null) {
                        if (mainClassName == currentClass && mainFuncAddr == -1) {
                            mainFuncAddr = addr;
                            foundMainClass = true;
                        }
                    } else if (mainFuncAddr == -1) {
                        mainFuncAddr = addr;
                    }
                }

                for (s in body)
                    genStatement(s);

                output.writeByte(OpCode.RET);

                functionLocals.set(funcKey, nextLocal);
                jumpPatches.push({ pos: jmpPos, target: output.length });

            case SVarDecl(name, type, value, isPublic, isStatic, isPrivate):
                if (name == null || name == "") {
                    new CompilerError(
                        "Variable without name in function " + currentFunction,
                        null, -1, -1, currentClass, currentFunction
                    ).report();
                }

                if (locals.exists(name)) {
                    new CompilerError(
                        'Variable \'$name\' shadows outer scope',
                        null, -1, -1, currentClass, currentFunction,
                        name, null, Severity.Warning
                    ).report();
                }

                if (value != null) {
                    genExpr(value);
                } else {
                    output.writeByte(OpCode.PUSH_NULL);
                }

                if (!locals.exists(name))
                    locals.set(name, nextLocal++);

                if (type != null)
                    localTypes.set(name, type);

                output.writeByte(OpCode.STORE);
                output.writeByte(locals.get(name));

            case SAssign(name, value):
                genExpr(value);

                if (locals.exists(name)) {
                    output.writeByte(OpCode.STORE);
                    output.writeByte(locals.get(name));
                    return;
                }

                var className = currentClass;
                while (className != null) {
                    var fullKey = className + "." + name;
                    if (variableModifiers.exists(fullKey)) {
                        var varMods = variableModifiers.get(fullKey);
                        if (!varMods.isStatic) {

                            output.writeByte(OpCode.LOAD);
                            output.writeByte(0);

                            var b = haxe.io.Bytes.ofString(name);
                            output.writeByte(OpCode.PUSH_STRING);
                            output.writeInt32(b.length);
                            output.write(b);

                            genExpr(value);
                            output.writeByte(OpCode.STORE_FIELD);
                            return;
                        }
                    }
                    className = classParents.get(className);
                }

                new CompilerError(
                    'Undefined variable ${name}',
                    null, -1, -1, currentClass, currentFunction
                ).report();
            case SAssignExpr(expr, value):
                switch (expr) {
                    case EIdentifier(name):
                        genExpr(value);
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
                    case EArrayAccess(array, index):
                        genExpr(array);
                        genExpr(index);
                        genExpr(value);
                        output.writeByte(OpCode.ARRAY_SET);
                    case EMemberAccess(obj, member):
                        switch (obj) {
                            case EThis:
                                output.writeByte(OpCode.LOAD);
                                output.writeByte(0);
                            case EIdentifier(n):
                                if (!locals.exists(n)) {
                                    new CompilerError(
                                        'Unknown object ${n}',
                                        null, -1, -1, currentClass, currentFunction
                                    ).report();
                                }
                                output.writeByte(OpCode.LOAD);
                                output.writeByte(locals.get(n));
                            default:
                                new CompilerError(
                                    "Complex assignment target",
                                    null, -1, -1, currentClass, currentFunction
                                ).report();
                        }

                        var b = haxe.io.Bytes.ofString(member);
                        output.writeByte(OpCode.PUSH_STRING);
                        output.writeInt32(b.length);
                        output.write(b);

                        genExpr(value);
                        output.writeByte(OpCode.STORE_FIELD);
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
                        var objName:String = "";
                        switch (obj) {
                            case EIdentifier(n): objName = n;
                            default: new CompilerError("Complex member access", null, -1, -1, currentClass, currentFunction).report();
                        }
                        var objType = getVarType(objName);
                        var fullName = resolveMethod(objType, member);
                        if (functionModifiers.exists(fullName)) {
                            var mods = functionModifiers.get(fullName);
                            if (mods.isPrivate && currentClass != mods.className) {
                                new CompilerError(
                                    'Cannot access private function ${member} of class ${mods.className}',
                                    null, -1, -1, currentClass, currentFunction
                                ).report();
                            }
                            if (mods.isStatic) {
                                for (a in args) genExpr(a);
                                if (args.length > 0) {
                                    output.writeByte(OpCode.CALL_ARGS);
                                    var pos = output.length; output.writeInt32(0); output.writeByte(0); output.writeByte(args.length);
                                    callPatches.push({pos:pos, name:fullName, argCount:args.length});
                                } else {
                                    output.writeByte(OpCode.CALL);
                                    var pos = output.length; output.writeInt32(0); output.writeByte(0);
                                    callPatches.push({pos:pos, name:fullName});
                                }
                            } else {
                                genExpr(obj);
                                var b = haxe.io.Bytes.ofString(member);
                                output.writeByte(OpCode.PUSH_STRING);
                                output.writeInt32(b.length);
                                output.write(b);
                                for (a in args) genExpr(a);
                                output.writeByte(OpCode.CALL_MEMBER);
                                output.writeByte(args.length);
                            }
                        } else {
                            new CompilerError('Method ${member} not found in ${objType}', null, -1, -1, currentClass, currentFunction).report();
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

    function getVarType(name:String):String {
        if (locals.exists(name)) return localTypes.get(name);
        var className = currentClass;
        while (className != null) {
            var fullKey = className + "." + name;
            if (variableModifiers.exists(fullKey)) {
                var varMods = variableModifiers.get(fullKey);
                if (varMods.className == className) {
                    return varMods.type;
                }
            }
            className = classParents.get(className);
        }
        if (functions.exists(name)) return name;
        return "unknown";
    }

    function resolveMethod(className:String, member:String):String {
        var c = className;
        if (c != null) {
            var idx = c.indexOf('<');
            if (idx != -1) c = c.substring(0, idx);
        }
        while (c != null) {
            var key = c + "." + member;
            if (functions.exists(key)) return key;
            c = classParents.get(c);
        }
        return null;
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
                if (locals.exists(name)) {
                    output.writeByte(OpCode.LOAD);
                    output.writeByte(locals.get(name));
                    return;
                }

                var className = currentClass;
                while (className != null) {
                    var fullKey = className + "." + name;
                    if (variableModifiers.exists(fullKey)) {
                        var varMods = variableModifiers.get(fullKey);
                        if (varMods.isStatic) {
                            var b = haxe.io.Bytes.ofString(fullKey);
                            output.writeByte(OpCode.LOAD_GLOBAL);
                            output.writeInt32(b.length);
                            output.write(b);
                            return;
                        } else {
                            output.writeByte(OpCode.LOAD);
                            output.writeByte(0);
                            var b = haxe.io.Bytes.ofString(name);
                            output.writeByte(OpCode.PUSH_STRING);
                            output.writeInt32(b.length);
                            output.write(b);
                            output.writeByte(OpCode.LOAD_FIELD);
                            return;
                        }
                    }
                    className = classParents.get(className);
                }
                var s = closestVar(name);
                var msg = 'Undefined variable ${name}';
                if (s != null) msg += ', did you mean ${s}?';
                new CompilerError(msg, null, -1, -1, currentClass, currentFunction).report();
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
                        switch (obj) {
                            case EArrayAccess(arr, idx):
                                genExpr(obj);
                                var b = haxe.io.Bytes.ofString(member);
                                output.writeByte(OpCode.PUSH_STRING);
                                output.writeInt32(b.length);
                                output.write(b);
                                for (a in args) genExpr(a);
                                output.writeByte(OpCode.CALL_MEMBER);
                                output.writeByte(args.length);
                                return;
                            default:
                        }

                        var objType = switch (obj) {
                            case EThis:
                                currentClass;
                            case EIdentifier(n):
                                getVarType(n);
                            default:
                                new CompilerError(
                                    "Complex member access not supported yet",
                                    null, -1, -1, currentClass, currentFunction
                                ).report();
                                "unknown";
                        };

                        var fullName = resolveMethod(objType, member);
                        if (fullName == null) {
                            new CompilerError(
                                'Method ${member} not found in ${objType} or parents',
                                null, -1, -1, currentClass, currentFunction
                            ).report();
                        }
                        var funcMods = functionModifiers.get(fullName);
                        if (funcMods.isPrivate && currentClass != funcMods.className) {
                            new CompilerError(
                                'Cannot access private function ${member} of class ${funcMods.className}',
                                null, -1, -1, currentClass, currentFunction
                            ).report();
                        }
                        if (funcMods.isStatic) {
                            for (a in args) genExpr(a);
                            if (args.length > 0) {
                                output.writeByte(OpCode.CALL_ARGS);
                                var callPos = output.length;
                                output.writeInt32(0);
                                output.writeByte(0);
                                output.writeByte(args.length);
                                callPatches.push({ pos: callPos, name: fullName, argCount: args.length });
                            } else {
                                output.writeByte(OpCode.CALL);
                                var callPos = output.length;
                                output.writeInt32(0);
                                output.writeByte(0);
                                callPatches.push({ pos: callPos, name: fullName });
                            }
                        } else {
                            genExpr(obj);
                            var b = haxe.io.Bytes.ofString(member);
                            output.writeByte(OpCode.PUSH_STRING);
                            output.writeInt32(b.length);
                            output.write(b);
                            for (a in args) genExpr(a);
                            output.writeByte(OpCode.CALL_MEMBER);
                            output.writeByte(args.length);
                        }
                    default:
                        new CompilerError(
                            "Invalid function call",
                            null, -1, -1, currentClass, currentFunction
                        ).report();
                }
            case EMemberAccess(obj, member):
                switch (obj) {
                    case EThis:
                        var className = currentClass;
                        var found = false;
                        while (className != null && !found) {
                            var fullKey = className + "." + member;
                            if (variableModifiers.exists(fullKey)) {
                                var varMods = variableModifiers.get(fullKey);
                                if (varMods.className == className) {
                                    if (!varMods.isStatic) {
                                        genExpr(EThis);
                                        var b = haxe.io.Bytes.ofString(member);
                                        output.writeByte(OpCode.PUSH_STRING);
                                        output.writeInt32(b.length);
                                        output.write(b);
                                        output.writeByte(OpCode.LOAD_FIELD);
                                    } else {
                                        var b = haxe.io.Bytes.ofString(fullKey);
                                        output.writeByte(OpCode.LOAD_GLOBAL);
                                        output.writeInt32(b.length);
                                        output.write(b);
                                    }
                                    found = true;
                                }
                            }
                            if (!found) {
                                className = classParents.get(className);
                            }
                        }
                        if (!found) {
                            new CompilerError('Undefined field ${member}', null, -1, -1, currentClass, currentFunction).report();
                        }
                    case EIdentifier(n):
                        var objType = getVarType(n);
                        var baseType = objType;
                        var lt = objType.indexOf('<');
                        if (lt != -1) baseType = objType.substring(0, lt);
                        var fullKey = baseType + "." + member;

                        var isClassRef = functions.exists(n) && !locals.exists(n);
                        if (isClassRef) {
                            if (variableModifiers.exists(fullKey)) {
                                var varMods = variableModifiers.get(fullKey);
                                if (varMods.className == baseType) {
                                    if (varMods.isPrivate && currentClass != objType) {
                                        new CompilerError(
                                            'Cannot access private variable ${member} of class ${objType}',
                                            null, -1, -1, currentClass, currentFunction
                                        ).report();
                                    }
                                    if (varMods.isStatic) {
                                        var b = haxe.io.Bytes.ofString(fullKey);
                                        output.writeByte(OpCode.LOAD_GLOBAL);
                                        output.writeInt32(b.length);
                                        output.write(b);
                                        return;
                                    } else {
                                        new CompilerError('Non-static variables cannot be accessed via class', null, -1, -1, currentClass, currentFunction).report();
                                    }
                                }
                            }
                            if (functionModifiers.exists(member)) {
                                var funcMods = functionModifiers.get(member);
                                if (funcMods.className == baseType) {
                                    if (funcMods.isPrivate && currentClass != objType) {
                                        new CompilerError(
                                            'Cannot access private function ${member} of class ${objType}',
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
                            new CompilerError('Cannot access member ${member} of class ${objType}', null, -1, -1, currentClass, currentFunction).report();
                        } else {
                            genExpr(EIdentifier(n));
                            var b = haxe.io.Bytes.ofString(member);
                            output.writeByte(OpCode.PUSH_STRING);
                            output.writeInt32(b.length);
                            output.write(b);
                            output.writeByte(OpCode.LOAD_FIELD);
                            return;
                        }
                    case EArrayAccess(arr, idx):
                        var objType = switch (arr) {
                            case EIdentifier(n2):
                                var arrType = getVarType(n2);
                                if (arrType.startsWith("array<")) {
                                    arrType.substring(6, arrType.length - 1);
                                } else {
                                    "unknown";
                                }
                            default:
                                new CompilerError("Complex member access not supported yet", null, -1, -1, currentClass, currentFunction).report();
                                "unknown";
                        };
                        var fullKey2 = objType + "." + member;
                        if (variableModifiers.exists(fullKey2)) {
                            var varMods2 = variableModifiers.get(fullKey2);
                            if (varMods2.className == objType) {
                                if (varMods2.isPrivate && currentClass != objType) {
                                    new CompilerError('Cannot access private variable ${member} of class ${objType}', null, -1, -1, currentClass, currentFunction).report();
                                }
                                genExpr(varMods2.value);
                                return;
                            }
                        }
                        if (functionModifiers.exists(member)) {
                            var funcMods2 = functionModifiers.get(member);
                            if (funcMods2.className == objType) {
                                if (funcMods2.isPrivate && currentClass != objType) {
                                    new CompilerError('Cannot access private function ${member} of class ${objType}', null, -1, -1, currentClass, currentFunction).report();
                                }
                                if (funcMods2.isStatic) {
                                    return;
                                } else {
                                    new CompilerError('Non-static functions cannot be accessed via class', null, -1, -1, currentClass, currentFunction).report();
                                }
                            }
                        }
                        new CompilerError('Cannot access member ${member} of class ${objType}', null, -1, -1, currentClass, currentFunction).report();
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
            case EArray(elements):
                for (e in elements) {
                    genExpr(e);
                }
                output.writeByte(OpCode.PUSH_ARRAY);
                output.writeInt32(elements.length);
            case EArrayAccess(array, index):
                genExpr(array);
                genExpr(index);
                output.writeByte(OpCode.ARRAY_GET);
            case EThis:
                output.writeByte(OpCode.LOAD);
                output.writeByte(0);
        }
    }

    function patchJumps() {
        var originalBytes = output.getBytes();
        var newOutput = new BytesOutput();
        var lastPos = 0;

        var sortedPatches = jumpPatches.copy();
        sortedPatches.sort(function(a, b) { return a.pos - b.pos; });

        for (p in sortedPatches) {
            newOutput.write(originalBytes.sub(lastPos, p.pos - lastPos));
            newOutput.writeInt32(p.target);
            lastPos = p.pos + 4;
        }

        if (lastPos < originalBytes.length) {
            newOutput.write(originalBytes.sub(lastPos, originalBytes.length - lastPos));
        }

        output = newOutput;
    }

    function patchCalls():BytesOutput {
        var originalBytes = output.getBytes();
        var newOutput = new BytesOutput();
        var lastPos = 0;

        var sortedPatches = callPatches.copy();
        sortedPatches.sort(function(a, b) { return a.pos - b.pos; });

        for (p in sortedPatches) {
            if (!functions.exists(p.name))
                new CompilerError(
                    'Undefined function ${p.name}()',
                    null, -1, -1, currentClass, currentFunction
                ).report();

            newOutput.write(originalBytes.sub(lastPos, p.pos - lastPos));

            var addr = functions.get(p.name);
            newOutput.writeInt32(addr);

            var locals = functionLocals.get(p.name);
            if (locals == null) {
                locals = 0;
            }
            newOutput.writeByte(locals);

            lastPos = p.pos + 5;
        }

        if (lastPos < originalBytes.length) {
            newOutput.write(originalBytes.sub(lastPos, originalBytes.length - lastPos));
        }
        
        return newOutput;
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
