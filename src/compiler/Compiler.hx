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
    public var isStdContext:Bool = false;

    var functions:Map<String, Int>;
    var functionLocals:Map<String, Int>;
    var returnTypes:Map<String,String> = new Map();
    var functionModifiers:Map<String, {isPublic:Bool, isStatic:Bool, isPrivate:Bool, className:String}>;
    var functionReturnTypes:Map<String, String> = new Map();
    var externFunctions:Map<String, String> = new Map();
    var variableModifiers:Map<String, {isPublic:Bool, isStatic:Bool, isPrivate:Bool, className:String, value:Expr, type:String}>;
    var classParents:Map<String, String> = new Map();

    var jumpPatches:Array<{ pos:Int, target:Int }>;
    var callPatches:Array<{ pos:Int, name:String, ?argCount:Int }>;
    var loopStack:Array<{ start:Int, breaks:Array<Int>, continues:Array<Int> }>;

    var currentClass:String = null;
    var currentFunction:String = null;
    var currentFunctionIsStatic:Bool = false;
    var currentFunctionIsPrivate:Bool = false;

    var locals:Map<String, Int>;
    var localTypes:Map<String, String>;
    var nextLocal:Int = 0;
    var debugLocations:Array<core.ByteCode.DebugLocation> = [];
    var structSchemas:String = "{}";

    var mainFuncAddr:Int = -1;
    var mainClassName:String = null;
    var foundMainClass:Bool = false;

    public function new() {
        output = new BytesOutput();
        functions = new Map();
        functionLocals = new Map();

        functionModifiers = new Map();
        externFunctions = new Map();
        variableModifiers = new Map();

        jumpPatches = [];
        callPatches = [];
        loopStack = [];

        locals = new Map();
        localTypes = new Map();
    }

    public function compile(ast:Array<Statement>, ?mainClass:String):ByteCode {
        debugLocations = [];
        ast = ClassInjection.merge(ast);
        this.mainClassName = mainClass;

        var typeChecker = new TypeChecker();
        typeChecker.check(ast);

        var schemas = new haxe.ds.StringMap<Dynamic>();
        for (stmt in ast) switch(stmt) {
            case SClass(name,_,body,_):
                for (field in body) switch(field) {
                    case SVarDecl("__struct_schema",_,EString(schema),_,_,_): schemas.set(name,haxe.Json.parse(schema));
                    default:
                }
            default:
        }
        structSchemas = haxe.Json.stringify(schemas);
        predeclareFunctions(ast);

        for (stmt in ast) {
            switch (stmt) {
                case SClass(name, parent, body, typeParams):
                    compileClass(name, parent, body, typeParams);
                case SExternClass(name, include, body):
                    compileExternClass(name, include, body);
                default:
            }
        }

        currentClass = null;
        currentFunction = null;

        // Reflection metadata is emitted after ECI merge and before main.
        var reflection = new haxe.ds.StringMap<Dynamic>();
        for (stmt in ast) switch (stmt) {
            case SClass(name, parent, body, _):
                var fields = new haxe.ds.StringMap<Dynamic>();
                var methods = new haxe.ds.StringMap<Dynamic>();
                var ctor:Dynamic = {allowed:true, arity:0, types:[]};
                for (member in body) switch (member) {
                    case SVarDecl(n, t, _, pub, stat, priv):
                        fields.set(n, {type:t, allowed:pub && !priv && !stat && !StringTools.startsWith(n,"__")});
                    case SFunction(n, params, ret, _, pub, stat, priv, _, _, ext, _):
                        if (n == "new") ctor = {allowed:pub && !priv && !ext, arity:params.length, types:[for (p in params) p.type]};
                        else methods.set(n, {allowed:pub && !priv && !stat && !ext, arity:params.length, types:[for (p in params) p.type], ret:ret});
                    default:
                }
                reflection.set(name, {parent:parent, fields:fields, methods:methods, ctor:ctor});
            default:
        }
        var reflectBytes = haxe.io.Bytes.ofString(haxe.Json.stringify(reflection));
        output.writeByte(OpCode.PUSH_STRING);
        output.writeInt32(reflectBytes.length);
        output.write(reflectBytes);
        var reflectKey = haxe.io.Bytes.ofString("__epsilon_reflection__");
        output.writeByte(OpCode.STORE_GLOBAL);
        output.writeInt32(reflectKey.length);
        output.write(reflectKey);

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
        for (key in functions.keys()) if (functions.get(key) == mainFuncAddr && functionLocals.exists(key)) mainLocals = functionLocals.get(key);
        output.writeByte(mainLocals);

        output.writeByte(OpCode.HALT);

        patchJumps();
        var patchedOutput = patchCalls();

        var result = new ByteCode(patchedOutput.getBytes(), debugLocations);
        DebugSource.clear();
        return result;
    }

    function compileClass(name:String, parent:Null<String>, body:Array<Statement>, typeParams:Array<String>) {
        if (name == null || name == "") {
            new CompilerError("Class without name", null, -1, -1).report();
        }
        currentClass = name;

        var constructor:Statement = null;
        for (s in body) {
            switch (s) {
                case SFunction("new", _, _, _, _, _, _, _, _, _, _):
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
        localTypes = new Map();
        nextLocal = 1;

        if (constructor != null) {
            switch (constructor) {
                case SFunction(_, params, _, _, _, _, _, _, _, _, _):
                    for (param in params) {
                        if (param.name == null || param.name == "") {
                            new CompilerError(
                                "Constructor parameter without name in class " + currentClass,
                                null, -1, -1, currentClass, "new"
                            ).report();
                        }
                        locals.set(param.name, nextLocal++);
                        localTypes.set(param.name, param.type);
                    }
                default:
            }
        }

        output.writeByte(OpCode.PUSH_OBJECT);
        output.writeByte(OpCode.STORE);
        output.writeByte(0);
        locals.set("this", 0);
        localTypes.set("this", currentClass);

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
                case SFunction(_, params, _, ctorBody, _, _, _, _, _, _, _):
                    emitDefaults(params);
                    for (s in ctorBody) genStatement(s);
                default:
            }
        }

        output.writeByte(OpCode.LOAD);
        output.writeByte(0);
        var b = haxe.io.Bytes.ofString("__tag__");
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
                case SFunction(fname, _, ret, _, isPublic, isStatic, isPrivate, _, _, _, _):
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

    function compileExternClass(name:String, include:String, body:Array<Statement>) {
        currentClass = name;
        for (s in body) {
            genStatement(s);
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
                            case SFunction(name, _, ret, _, isPublic, isStatic, isPrivate, _, _, isExtern, nativeName):
                                var funcName = (name == "new") ? currentClass : (name == "main") ? "main" : currentClass + "." + name;
                                returnTypes.set(funcName, ret);
                                if (!functions.exists(funcName))
                                    functions.set(funcName, -1);
                                functionModifiers.set(funcName, {isPublic: isPublic, isStatic: isStatic, isPrivate: isPrivate, className: currentClass});
                                if (isExtern) externFunctions.set(funcName, nativeName != null ? nativeName : funcName);
                            case SVarDecl(name, type, value, isPublic, isStatic, isPrivate):
                                variableModifiers.set(currentClass + "." + name, {isPublic: isPublic, isStatic: isStatic, isPrivate: isPrivate, className: currentClass, value: value, type: type});
                            default:
                        }
                    }
                case SExternClass(className, include, body):
                    currentClass = className;
                    if (!functions.exists(className))
                        functions.set(className, -1);
                    functionModifiers.set(className, {isPublic: true, isStatic: false, isPrivate: false, className: currentClass});
                    for (s in body) {
                        switch (s) {
                            case SFunction(name, _, _, _, isPublic, isStatic, isPrivate, _, _, _, _):
                                var funcName = currentClass + "." + name;
                                if (!functions.exists(funcName))
                                    functions.set(funcName, -1);
                                functionModifiers.set(funcName, {isPublic: isPublic, isStatic: isStatic, isPrivate: isPrivate, className: currentClass});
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
            case SFunction(_,_,_,_,_,_,_,_,_,_,_) | SBlock(_) | SClass(_,_,_,_) | SClassInjection(_,_) | SExternClass(_,_,_) | SImport(_):
            default:
                var location = DebugSource.lookup(stmt);
                if (location != null && location.file != null && location.file != "") {
                    var slots:Array<{name:String,slot:Int}> = [];
                    for (name in locals.keys()) slots.push({name:name,slot:locals.get(name)});
                    debugLocations.push({pc:output.length,file:location.file,line:location.line,
                        functionName:(currentClass == null ? "" : currentClass + ".") + (currentFunction == null ? "" : currentFunction), slots:slots});
                }
        }
        switch (stmt) {
            case SFunction(name, params, _, body, isPublic, isStatic, isPrivate, _, _, isExtern, nativeName):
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
                if (isExtern) {
                    var funcKey:String = (currentClass != null ? currentClass + "." + name : name);
                    externFunctions.set(funcKey, nativeName != null ? nativeName : funcKey);
                    functionModifiers.set(name, {isPublic: isPublic, isStatic: isStatic, isPrivate: isPrivate, className: currentClass});
                    functions.set(funcKey, 0);
                    functionLocals.set(funcKey, 0);
                    jumpPatches.push({ pos: jmpPos, target: output.length });
                    return;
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
                    localTypes.set("this", currentClass);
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

                emitDefaults(params);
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

                var inferredType = type;
                if (type == null && value != null) {
                    inferredType = inferExprType(value);
                }
                
                if (inferredType != null)
                    localTypes.set(name, inferredType);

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
            case SExpr(expr):
                genExpr(expr);
                output.writeByte(OpCode.POP);
            case SCompoundAssign(expr, op, value):
                var target = prepareUpdateTarget(expr);
                genStatement(SAssignExpr(target, EBinOp(target, op, value)));
            case SAssignExpr(expr, value):
                var global = updateGlobalKey(expr);
                if (global != null) {
                    genExpr(value); genGlobalStore(global); return;
                }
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
                        output.writeByte(OpCode.POP);
                    case EMemberAccess(obj, member, _):
                        genExpr(obj);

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
                if (emitMapCall(func,args)) { output.writeByte(OpCode.POP); return; }
                if (emitTypedJson(func,args)) return;
                if (emitCallbackCall(func,args)) return;
                switch(func) {
                    case EIdentifier(name):
                        if (name == "println" && args.length == 1) {
                            genExpr(args[0]);
                            output.writeByte(OpCode.PRINT);
                            return;
                        }
                        if (name == "call_native") {
                            new CompilerError("call_native() was removed; declare an extern fn instead", null, -1, -1, currentClass, currentFunction).report();
                            return;
                        }
                        if (!functions.exists(name)) {
                            var s = closestFunction(name);
                            var msg = 'Undefined function ${name}()';
                            if (s != null) msg += ', did you mean ${s}()?';
                            new CompilerError(msg, null, -1, -1, currentClass, currentFunction).report();
                        }
                        if (externFunctions.exists(name)) {
                            var nativeName = externFunctions.get(name);
                            for (a in args) genExpr(a);
                            var b = haxe.io.Bytes.ofString(nativeName);
                            output.writeByte(OpCode.PUSH_STRING);
                            output.writeInt32(b.length);
                            output.write(b);
                            output.writeByte(OpCode.CALL_NATIVE);
                            output.writeByte(args.length);
                            return;
                        }
                        for (a in args) genExpr(a);
                        if (args.length > 0) {
                            output.writeByte(OpCode.CALL_ARGS);
                            var pos = output.length; output.writeInt32(0); output.writeByte(0); output.writeByte(args.length);
                            output.writeByte(0);
                            callPatches.push({pos:pos, name:name, argCount:args.length});
                        } else {
                            output.writeByte(OpCode.CALL);
                            var pos = output.length; output.writeInt32(0); output.writeByte(0);
                            callPatches.push({pos:pos, name:name});
                        }
                        return;
                    case EMemberAccess(obj, member, _):
                        var objType = switch (obj) {
                            case EThis:
                                if (currentClass == null || currentFunctionIsStatic || !locals.exists("this")) {
                                    new CompilerError("Cannot use this outside an instance function", null, -1, -1, currentClass, currentFunction).report();
                                }
                                currentClass;
                            case EIdentifier(n):
                                getVarType(n);
                            default:
                                inferExprType(obj);
                        };

                        var fullName = resolveMethod(objType, member);
                        if (fullName != null && functionModifiers.exists(fullName)) {
                            var mods = functionModifiers.get(fullName);
                            if (mods.isPrivate && currentClass != mods.className) {
                                new CompilerError(
                                    'Cannot access private function ${member} of class ${mods.className}',
                                    null, -1, -1, currentClass, currentFunction
                                ).report();
                            }

                            if (externFunctions.exists(fullName)) {
                                var nativeName = externFunctions.get(fullName);
                                for (a in args) genExpr(a);
                                var b = haxe.io.Bytes.ofString(nativeName);
                                output.writeByte(OpCode.PUSH_STRING);
                                output.writeInt32(b.length);
                                output.write(b);
                                output.writeByte(OpCode.CALL_NATIVE);
                                output.writeByte(args.length);
                                return;
                            }

                            if (mods.isStatic) {
                                for (a in args) genExpr(a);
                                if (args.length > 0) {
                                    output.writeByte(OpCode.CALL_ARGS);
                                    var pos = output.length; output.writeInt32(0); output.writeByte(0); output.writeByte(args.length);
                                    output.writeByte(0);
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
            case SContinue:
                if (loopStack.length == 0) {
                    new CompilerError("continue can only be used inside a loop", null, -1, -1, currentClass, currentFunction).report();
                    return;
                }
                var loop = loopStack[loopStack.length - 1];
                output.writeByte(OpCode.JMP);
                loop.continues.push(output.length);
                output.writeInt32(0);
            case SBreak:
                if (loopStack.length == 0) {
                    new CompilerError("break can only be used inside a loop", null, -1, -1, currentClass, currentFunction).report();
                    return;
                }
                var loop = loopStack[loopStack.length - 1];
                output.writeByte(OpCode.JMP);
                loop.breaks.push(output.length);
                output.writeInt32(0);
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
                loopStack.push({ start: loopStart, breaks: [], continues: [] });
                genExpr(condition);
                output.writeByte(OpCode.JMP_IF_FALSE);
                var exitJmpPos = output.length;
                output.writeInt32(0);

                genStatement(body);
                for (pos in loopStack[loopStack.length - 1].continues) jumpPatches.push({pos: pos, target: loopStart});

                output.writeByte(OpCode.JMP);
                output.writeInt32(loopStart);

                jumpPatches.push({ pos: exitJmpPos, target: output.length });
                var finishedLoop = loopStack.pop();
                for (pos in finishedLoop.breaks) jumpPatches.push({pos: pos, target: output.length});
            case SFor(init, condition, update, body):
                genStatement(init);
                var loopStart = output.length;
                loopStack.push({ start: loopStart, breaks: [], continues: [] });
                genExpr(condition);
                output.writeByte(OpCode.JMP_IF_FALSE);
                var exitJmpPos = output.length;
                output.writeInt32(0);

                genStatement(body);
                for (pos in loopStack[loopStack.length - 1].continues) jumpPatches.push({pos: pos, target: output.length});
                genStatement(update);

                output.writeByte(OpCode.JMP);
                output.writeInt32(loopStart);

                jumpPatches.push({ pos: exitJmpPos, target: output.length });
                var finishedLoop = loopStack.pop();
                for (pos in finishedLoop.breaks) jumpPatches.push({pos: pos, target: output.length});
            case SForIn(varName, arrayExpr, body):
                var iterType = inferExprType(arrayExpr);
                genExpr(arrayExpr);
                if (MapType.isMap(iterType)) {
                    genExpr(EString("std_map_keys")); output.writeByte(OpCode.CALL_NATIVE); output.writeByte(1);
                    localTypes.set(varName,MapType.parts(iterType)[0]);
                } else if (iterType != null && iterType.startsWith("array<")) localTypes.set(varName,iterType.substring(6,iterType.length-1));
                var arraySlot = nextLocal++;
                output.writeByte(OpCode.STORE);
                output.writeByte(arraySlot);
                output.writeByte(OpCode.PUSH_INT);
                output.writeInt32(0);

                var indexSlot = nextLocal++;
                output.writeByte(OpCode.STORE);
                output.writeByte(indexSlot);
                locals.set(varName, nextLocal);

                var loopVarSlot = nextLocal++;
                var loopStart = output.length;
                output.writeByte(OpCode.LOAD);
                output.writeByte(indexSlot);
                output.writeByte(OpCode.LOAD);
                output.writeByte(arraySlot);

                var lenKey = haxe.io.Bytes.ofString("length");
                output.writeByte(OpCode.PUSH_STRING);
                output.writeInt32(lenKey.length);
                output.write(lenKey);
                output.writeByte(OpCode.LOAD_FIELD);
                output.writeByte(OpCode.LT);
                output.writeByte(OpCode.JMP_IF_FALSE);

                var exitJmpPos = output.length;
                output.writeInt32(0);
                output.writeByte(OpCode.LOAD);
                output.writeByte(arraySlot);
                output.writeByte(OpCode.LOAD);
                output.writeByte(indexSlot);
                output.writeByte(OpCode.ARRAY_GET);
                output.writeByte(OpCode.STORE);
                output.writeByte(loopVarSlot);
                loopStack.push({start: loopStart, breaks: [], continues: []});
                genStatement(body);
                for (pos in loopStack[loopStack.length - 1].continues) jumpPatches.push({pos: pos, target: output.length});

                output.writeByte(OpCode.LOAD);
                output.writeByte(indexSlot);
                output.writeByte(OpCode.PUSH_INT);
                output.writeInt32(1);
                output.writeByte(OpCode.ADD);
                output.writeByte(OpCode.STORE);
                output.writeByte(indexSlot);
                output.writeByte(OpCode.JMP);
                output.writeInt32(loopStart);
                jumpPatches.push({ pos: exitJmpPos, target: output.length });
                var finishedLoop = loopStack.pop();
                for (pos in finishedLoop.breaks) jumpPatches.push({pos: pos, target: output.length});
            default:
        }
    }

    function getVarType(name:String):String {
        if (locals.exists(name)) {
            var t = localTypes.get(name);
            return t != null ? t : "unknown";
        }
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

    function emitTypedJson(func:Expr,args:Array<Expr>):Bool {
        var typed = StructJson.target(func);
        if (typed == null) return false;
        genExpr(args[0]); genExpr(EString(typed.type)); genExpr(EString(structSchemas));
        genExpr(EString("std_json_typed_" + typed.mode));
        output.writeByte(OpCode.CALL_NATIVE); output.writeByte(3);
        return true;
    }
    function updateGlobalKey(expr:Expr):String {
        var cls:String = null; var member:String = null;
        switch (expr) {
            case EIdentifier(n) if (!locals.exists(n)): cls = currentClass; member = n;
            case EMemberAccess(EIdentifier(n), m, _) if (!locals.exists(n) && functions.exists(n)): cls = n; member = m;
            case EMemberAccess(EThis, m, _): cls = currentClass; member = m;
            default:
        }
        while (cls != null) {
            var key = cls + "." + member;
            if (variableModifiers.exists(key)) return variableModifiers.get(key).isStatic ? key : null;
            cls = classParents.get(cls);
        }
        return null;
    }
    function genGlobalStore(key:String):Void {
        var b = haxe.io.Bytes.ofString(key);
        output.writeByte(OpCode.STORE_GLOBAL); output.writeInt32(b.length); output.write(b);
    }
    function prepareUpdateTarget(expr:Expr):Expr {
        if (updateGlobalKey(expr) != null) return expr;
        return switch (expr) {
            case EMemberAccess(obj, member, position): EMemberAccess(cacheOperand(obj), member, position);
            case EArrayAccess(arr, idx): EArrayAccess(cacheOperand(arr), cacheOperand(idx));
            case EIdentifier(n) if (!locals.exists(n)):
                EMemberAccess(EThis, n, {file:"", source:"", line:0, column:0});
            default: expr;
        };
    }
    function cacheOperand(expr:Expr):Expr {
        genExpr(expr);
        var name = "$operand" + nextLocal;
        if (nextLocal >= 255) new CompilerError("Too many local slots for expression temporaries", null, -1, -1, currentClass, currentFunction).report();
        locals.set(name, nextLocal++);
        localTypes.set(name, inferExprType(expr));
        output.writeByte(OpCode.STORE); output.writeByte(locals.get(name));
        return EIdentifier(name);
    }
    function inferExprType(expr:Expr):String {
        return switch (expr) {
            case EUpdate(target, _, _): inferExprType(target);
            case EInt(_): "int";
            case EFloat(_): "float";
            case EString(_): "str";
            case EBool(_): "bool";
            case EThis: currentClass;
            case EIdentifier(n): getVarType(n);
            case ENew(n, _): n;
            case ELambda(params,ret,_): CallbackType.make([for(p in params) p.type],ret);
            case EMap(keys, values):
                "map<"+(keys.length == 0 ? "dyn" : inferExprType(keys[0]))+","+(values.length == 0 ? "dyn" : inferExprType(values[0]))+">";
            case EArrayAccess(arr, _):
                var t = inferExprType(arr);
                if (MapType.isMap(t)) return MapType.parts(t)[1];
                t != null && t.startsWith("array<") ? t.substring(6,t.length-1) : "unknown";
            case EArray(items):
                var t = items.length == 0 ? "dyn" : inferExprType(items[0]);
                for (item in items) if (inferExprType(item) != t) t = "dyn";
                "array<" + t + ">";
            case EMemberAccess(obj, member, _):
                var cls = inferExprType(obj);
                if (cls != null && cls.indexOf("<") >= 0) cls = cls.substring(0,cls.indexOf("<"));
                var t = "unknown";
                while (cls != null) {
                    var key = cls + "." + member;
                    if (variableModifiers.exists(key)) { t = variableModifiers.get(key).type; break; }
                    cls = classParents.get(cls);
                }
                t;
            case ECall(func, _): inferCallReturnType(func);
            case EBinOp(l, op, r):
                var a = inferExprType(l); var b = inferExprType(r);
                if (["==","!=","<",">","<=",">=","and","or","xor"].contains(op)) "bool";
                else if (op == "+" && (a == "str" || b == "str")) "str";
                else if (a == "float" || b == "float") "float";
                else if (a == "int" && b == "int") "int";
                else "unknown";
        };
    }
    function emitMapCall(func:Expr,args:Array<Expr>):Bool {
        switch(func) {
            case EMemberAccess(obj,m,_):
                if (!MapType.isMap(inferExprType(obj))) return false;
                genExpr(obj); for (a in args) genExpr(a);
                genExpr(EString("std_map_"+m)); output.writeByte(OpCode.CALL_NATIVE); output.writeByte(args.length+1);
                return true;
            default: return false;
        }
    }
    function inferCallReturnType(func:Expr):String {
        switch(func) {
            case EMemberAccess(obj,m,_):
                var t = inferExprType(obj);
                if (MapType.isMap(t)) { var sig = MapType.signature(t,m); if (sig != null) return sig.ret; }
            default:
        }
        var typed = StructJson.target(func); if (typed != null) return typed.type;
        var cb = callbackType(func); if (CallbackType.isCallback(cb)) return CallbackType.split(cb).ret;
        var key = switch (func) {
            case EIdentifier(n): resolveMethod(currentClass,n);
            case EMemberAccess(obj, member, _): resolveMethod(inferExprType(obj),member);
            default: null;
        };
        return key != null && returnTypes.exists(key) ? returnTypes.get(key) : "unknown";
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

    function emitDefaults(params:Array<Parameter>):Void {
        for (p in params) if (p.defaultValue != null) {
            output.writeByte(OpCode.LOAD); output.writeByte(locals.get(p.name));
            output.writeByte(OpCode.PUSH_NULL); output.writeByte(OpCode.EQ);
            output.writeByte(OpCode.JMP_IF_FALSE); var pos = output.length; output.writeInt32(0);
            genExpr(p.defaultValue); output.writeByte(OpCode.STORE); output.writeByte(locals.get(p.name));
            jumpPatches.push({pos:pos,target:output.length});
        }
    }
    function callbackType(func:Expr):String {
        return switch(func) {
            case EIdentifier(n): getVarType(n);
            case EMemberAccess(obj, member, _):
                var cls = switch(obj) { case EThis: currentClass; case EIdentifier(n): getVarType(n); default: null; };
                var t:String = null;
                while (cls != null) { var key = cls + "." + member; if (variableModifiers.exists(key)) { t = variableModifiers.get(key).type; break; } cls = classParents.get(cls); }
                t;
            case ELambda(params,ret,_): CallbackType.make([for(p in params) p.type],ret);
            default: null;
        };
    }
    function emitCallbackCall(func:Expr,args:Array<Expr>):Bool {
        if (!CallbackType.isCallback(callbackType(func))) return false;
        genExpr(func); for (a in args) genExpr(a);
        output.writeByte(OpCode.CALL_CALLBACK); output.writeByte(args.length);
        return true;
    }
    function emitLambda(params:Array<Parameter>, ret:String, body:Array<Statement>):Void {
        var savedLocals = locals; var savedTypes = localTypes; var savedNext = nextLocal; var savedLoops = loopStack;
        var captures = savedNext;
        locals = savedLocals.copy(); localTypes = savedTypes.copy(); loopStack = [];
        for (p in params) { locals.set(p.name,nextLocal++); localTypes.set(p.name,p.type); }
        output.writeByte(OpCode.JMP); var skip = output.length; output.writeInt32(0);
        var addr = output.length;
        emitDefaults(params);
        for (s in body) genStatement(s);
        output.writeByte(OpCode.RET);
        var count = nextLocal;
        jumpPatches.push({pos:skip,target:output.length});
        locals = savedLocals; localTypes = savedTypes; nextLocal = savedNext; loopStack = savedLoops;
        if (count > 255 || captures > 255 || params.length > 255) throw "Callback local limit exceeded";
        output.writeByte(OpCode.MAKE_CALLBACK); output.writeInt32(addr); output.writeByte(count); output.writeByte(captures); output.writeByte(params.length);
    }
    function genExpr(expr:Expr) {
        switch (expr) {
            case ELambda(params,ret,body): emitLambda(params,ret,body);
            case EUpdate(target, delta, prefix):
                var dest = prepareUpdateTarget(target);
                var oldValue = cacheOperand(dest);
                var newValue = cacheOperand(EBinOp(oldValue, delta > 0 ? "+" : "-", EInt(1)));
                genStatement(SAssignExpr(dest, newValue));
                genExpr(prefix ? newValue : oldValue);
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
                else if (op == "%") output.writeByte(OpCode.MOD);
                else if (op == "<") output.writeByte(OpCode.LT);
                else if (op == ">") output.writeByte(OpCode.GT);
                else if (op == "<=") output.writeByte(OpCode.LE);
                else if (op == ">=") output.writeByte(OpCode.GE);
                else if (op == "==") output.writeByte(OpCode.EQ);
                else if (op == "!=") output.writeByte(OpCode.NE);
                else if (op == "and") output.writeByte(OpCode.AND);
                else if (op == "or") output.writeByte(OpCode.OR);
                else if (op == "xor") output.writeByte(OpCode.XOR);
            case ECall(func, args):
                if (emitMapCall(func,args)) return;
                if (emitTypedJson(func,args)) return;
                if (emitCallbackCall(func,args)) return;
                switch (func) {
                    case EIdentifier(fname):
                        genStatement(SCall(EIdentifier(fname), args));
                    case EMemberAccess(obj, member, _):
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
                                if (currentClass == null || currentFunctionIsStatic || !locals.exists("this")) {
                                    new CompilerError("Cannot use this outside an instance function", null, -1, -1, currentClass, currentFunction).report();
                                }
                                currentClass;
                            case EIdentifier(n):
                                var t = getVarType(n);
                                // Check if it's a known class (for static method calls)
                                if (t == "unknown" && functions.exists(n)) {
                                    n;  // It's a class
                                } else {
                                    t;
                                }
                            default:
                                inferExprType(obj);
                        };

                        // Handle built-in string methods
                        if (objType == "str" && ["trim", "length", "toUpperCase", "toLowerCase", "charAt", "substring", "indexOf", "split", "replace"].contains(member)) {
                            var nativeName = "std_str_" + member;
                            genExpr(obj);
                            for (a in args) genExpr(a);
                            var b = haxe.io.Bytes.ofString(nativeName);
                            output.writeByte(OpCode.PUSH_STRING);
                            output.writeInt32(b.length);
                            output.write(b);
                            output.writeByte(OpCode.CALL_NATIVE);
                            output.writeByte(args.length + 1); // +1 for the object itself
                            return;
                        }

                        var fullName = resolveMethod(objType, member);
                        if (fullName == null) {
                            new CompilerError(
                                'Method ${member} not found in ${objType} or parents',
                                null, -1, -1, currentClass, currentFunction
                            ).report();
                        }
                        
                        // Check if it's an extern function that needs CALL_NATIVE
                        if (externFunctions.exists(fullName)) {
                            var nativeName = externFunctions.get(fullName);
                            for (a in args) genExpr(a);
                            var b = haxe.io.Bytes.ofString(nativeName);
                            output.writeByte(OpCode.PUSH_STRING);
                            output.writeInt32(b.length);
                            output.write(b);
                            output.writeByte(OpCode.CALL_NATIVE);
                            output.writeByte(args.length);
                            return;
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
                                output.writeByte(0);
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
            case EMemberAccess(obj, member, _):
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
                            var objType = getVarType(n);
                            
                            // Handle built-in string properties/methods
                            if (objType == "str" && ["trim", "length", "toUpperCase", "toLowerCase", "charAt", "substring", "indexOf", "split", "replace"].contains(member)) {
                                var nativeName = "std_str_" + member;
                                genExpr(EIdentifier(n));
                                var b = haxe.io.Bytes.ofString(nativeName);
                                output.writeByte(OpCode.PUSH_STRING);
                                output.writeInt32(b.length);
                                output.write(b);
                                output.writeByte(OpCode.CALL_NATIVE);
                                output.writeByte(1); // just the object itself
                                return;
                            }
                            
                            genExpr(EIdentifier(n));
                            var b = haxe.io.Bytes.ofString(member);
                            output.writeByte(OpCode.PUSH_STRING);
                            output.writeInt32(b.length);
                            output.write(b);
                            output.writeByte(OpCode.LOAD_FIELD);
                            return;
                        }
                    default:
                        genExpr(obj);
                        genExpr(EString(member));
                        output.writeByte(OpCode.LOAD_FIELD);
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
                    output.writeByte(1);
                    callPatches.push({ pos: callPos, name: className, argCount: args.length });
                } else {
                    output.writeByte(OpCode.CALL_ARGS);
                    var callPos = output.length;
                    output.writeInt32(0);
                    output.writeByte(0);
                    output.writeByte(0);
                    output.writeByte(1);
                    callPatches.push({ pos: callPos, name: className, argCount: 0 });
                }
            case EMap(keys, values):
                for (i in 0...keys.length) { genExpr(keys[i]); genExpr(values[i]); }
                output.writeByte(OpCode.PUSH_MAP); output.writeInt32(keys.length);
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
                if (currentClass == null || currentFunctionIsStatic || !locals.exists("this")) {
                    new CompilerError("Cannot use this outside an instance function", null, -1, -1, currentClass, currentFunction).report();
                    return;
                }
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
