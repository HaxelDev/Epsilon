package compiler;

import compiler.Expr;

using StringTools;

class TypeChecker {
    var currentClass:String = null;
    var currentFunction:String = null;

    var locals:Map<String, String> = new Map();
    var globals:Map<String, String> = new Map();

    public var classMembers:Map<String, Map<String, String>> = new Map();

    var classParents:Map<String, String> = new Map();
    var functionSignatures:Map<String, Map<String, {params:Array<Parameter>, retType:String}>> = new Map();
    var classTypeParams:Map<String, Array<String>> = new Map();
    var builtIns:Map<String, String> = ["println" => "void"];

    public function new() {}

    function predeclareClassMembers(ast:Array<Statement>) {
        for (stmt in ast) {
            switch (stmt) {
                case SClass(className, parent, body, typeParams):
                    currentClass = className;
                    classMembers.set(className, new Map());
                    if (parent != null) {
                        classParents.set(className, parent);
                    }
                    for (s in body) {
                        switch (s) {
                            case SVarDecl(name, type, _, _, _, _):
                                classMembers.get(className).set(name, type);
                            default:
                        }
                    }
                    classTypeParams.set(className, typeParams);
                    currentClass = null;
                case SExternClass(className, _, body):
                    currentClass = className;
                    classMembers.set(className, new Map());
                    for (s in body) {
                        switch (s) {
                            case SVarDecl(name, type, _, _, _, _):
                                classMembers.get(className).set(name, type);
                            default:
                        }
                    }
                    classTypeParams.set(className, []);
                    currentClass = null;
                default:
            }
        }
    }

    function mapError(msg:String):Void {
        new CompilerError(msg,null,-1,-1,currentClass,currentFunction).report();
    }
    function getElementType(arrayType:String):String {
        if (MapType.isMap(arrayType)) return MapType.parts(arrayType)[0];
        if (arrayType == "array") return "dyn";
        if (arrayType.startsWith("array<")) {
            return arrayType.substring(6, arrayType.length - 1);
        }
        return "unknown";
    }

    function inferArrayType(elements: Array<Expr>):String {
        if (elements.length == 0) return "array<dyn>";
        var elementType = checkExpr(elements[0]);
        for (i in 1...elements.length) {
            if (checkExpr(elements[i]) != elementType) return "array<dyn>";
        }
        return "array<" + elementType + ">";
    }

    function isCompatibleArrayType(declaredType:String, inferredType:String):Bool {
        if (declaredType == inferredType) return true;
        if (declaredType == "array<dyn>") return true;
        if (inferredType == "array<dyn>") return true;
        if (declaredType.startsWith("array<") && inferredType.startsWith("array<")) {
            var declaredElement = getElementType(declaredType);
            var inferredElement = getElementType(inferredType);
            return isCompatibleType(declaredElement, inferredElement) || declaredElement == "dyn";
        }
        return false;
    }

    function isSubclassOf(childClass:String, parentClass:String):Bool {
        if (childClass == parentClass) return true;
        if (classParents.exists(childClass)) {
            var parent = classParents.get(childClass);
            return isSubclassOf(parent, parentClass);
        }
        return false;
    }

    function isCompatibleType(declaredType:String, valueType:String):Bool {
        if (MapType.isMap(declaredType) && MapType.isMap(valueType)) {
            if (valueType == "map<dyn,dyn>") return true;
            return declaredType == valueType;
        }
        var d = stripGeneric(declaredType);
        var v = stripGeneric(valueType);
        if (d == v) return true;
        if (d == "dyn") return true;
        if (d == "float" && v == "int") return true;

        if (!isBuiltInType(d) && !isBuiltInType(v)) {
            if (isSubclassOf(v, d)) return true;
        }
        return false;
    }

    function stripGeneric(t:String):String {
        if (t == null || CallbackType.isCallback(t)) return t;
        var idx = t.indexOf('<');
        if (idx == -1) return t;
        return t.substring(0, idx);
    }

    function isBuiltInType(type:String):Bool {
        return type != null && (["int", "float", "str", "bool", "void", "dyn", "map"].contains(type) || MapType.isMap(type) || type.startsWith("array") || CallbackType.isCallback(type));
    }

    function isCompatible(declaredType:String, valueType:String):Bool {
        if (isCompatibleArrayType(declaredType, valueType)) return true;
        return isCompatibleType(declaredType, valueType);
    }

    function getMemberType(className:String, member:String):String {
        if (classMembers.exists(className)) {
            var members = classMembers.get(className);
            if (members.exists(member)) {
                return members.get(member);
            }
        }
        if (classParents.exists(className)) {
            var parent = classParents.get(className);
            return getMemberType(parent, member);
        }
        return null;
    }

    function getFunctionType(className:String, func:String):String {
        if (functionSignatures.exists(className)) {
            var sigs = functionSignatures.get(className);
            if (sigs.exists(func)) return sigs.get(func).retType;
        }
        if (classParents.exists(className)) {
            var parent = classParents.get(className);
            return getFunctionType(parent, func);
        }
        return null;
    }

    function findFunctionSignature(className:String, member:String):Dynamic {
        var current = className;
        while (current != null) {
            if (functionSignatures.exists(current)) {
                var signatures = functionSignatures.get(current);
                if (signatures.exists(member)) {
                    return { owner: current, signature: signatures.get(member) };
                }
            }
            current = classParents.get(current);
        }
        return null;
    }

    function availableMembers(className:String):Array<String> {
        var names:Array<String> = [];
        var current = className;
        while (current != null) {
            if (classMembers.exists(current)) {
                for (memberName in classMembers.get(current).keys()) {
                    if (!names.contains(memberName)) names.push(memberName);
                }
            }
            if (functionSignatures.exists(current)) {
                for (memberName in functionSignatures.get(current).keys()) {
                    if (!names.contains(memberName)) names.push(memberName);
                }
            }
            current = classParents.get(current);
        }
        if (className == "str") {
            for (memberName in ["trim", "length", "toUpperCase", "toLowerCase", "charAt", "substring", "indexOf", "split", "replace"]) {
                if (!names.contains(memberName)) names.push(memberName);
            }
        }
        if (className != null && className.startsWith("array")) {
            if (!names.contains("length")) names.push("length");
        }
        names.sort(Reflect.compare);
        return names;
    }

    function reportUnknownMember(receiverType:String, member:String, candidates:Array<String>, accessKind:String, ?position:Dynamic):Void {
        var message = 'Unknown ${accessKind} "${member}" on type "${receiverType}".';
        var bestMatch:String = null;
        var bestDistance = 3;
        for (candidate in candidates) {
            var distance = editDistance(member, candidate);
            if (distance < bestDistance) {
                bestDistance = distance;
                bestMatch = candidate;
            }
        }
        if (bestMatch != null) {
            message += ' Did you mean "${bestMatch}"?';
        } else if (candidates.length > 0) {
            var shown = candidates.slice(0, 8).join(", ");
            message += ' Available members: ${shown}.';
            if (candidates.length > 8) message += ' And ${candidates.length - 8} more.';
        } else {
            message += ' This type has no accessible members.';
        }
        new CompilerError(
            message,
            position != null ? position.file : null,
            position != null ? position.line : -1,
            position != null ? position.column : -1,
            currentClass,
            currentFunction,
            member,
            position != null ? position.source : null
        ).report();
    }

    function editDistance(left:String, right:String):Int {
        var previous:Array<Int> = [];
        for (index in 0...(right.length + 1)) previous.push(index);
        for (leftIndex in 1...(left.length + 1)) {
            var current:Array<Int> = [leftIndex];
            for (rightIndex in 1...(right.length + 1)) {
                var substitutionCost = left.charAt(leftIndex - 1) == right.charAt(rightIndex - 1) ? 0 : 1;
                var deletion = previous[rightIndex] + 1;
                var insertion = current[rightIndex - 1] + 1;
                var substitution = previous[rightIndex - 1] + substitutionCost;
                current.push(Std.int(Math.min(Math.min(deletion, insertion), substitution)));
            }
            previous = current;
        }
        return previous[right.length];
    }

    function stringMethodSignature(member:String):Dynamic {
        return switch (member) {
            case "trim" | "toUpperCase" | "toLowerCase": { retType: "str", params: [] };
            case "length": { retType: "int", params: [] };
            case "charAt": { retType: "str", params: [{ name: "index", type: "int" }] };
            case "substring": { retType: "str", params: [{ name: "start", type: "int" }, { name: "end", type: "int" }] };
            case "indexOf": { retType: "int", params: [{ name: "value", type: "str" }] };
            case "split": { retType: "array<str>", params: [{ name: "separator", type: "str" }] };
            case "replace": { retType: "str", params: [{ name: "search", type: "str" }, { name: "replacement", type: "str" }] };
            default: null;
        };
    }

    function checkCallArguments(owner:String, member:String, signature:Dynamic, argumentTypes:Array<String>, ?position:Dynamic):Void {
        var parameters:Array<Parameter> = signature.params;
        var required = parameters.length;
        while (required > 0 && parameters[required-1].defaultValue != null) required--;
        if (argumentTypes.length < required || argumentTypes.length > parameters.length) {
            var expected = parameters.length == 1 ? "1 argument" : '${parameters.length} arguments';
            var received = argumentTypes.length == 1 ? "1 argument" : '${argumentTypes.length} arguments';
            var parameterTypes = [for (parameter in parameters) parameter.type].join(", ");
            var detail = parameters.length == 0 ? "no parameters" : 'parameter types: ${parameterTypes}';
            new CompilerError(
                'Method ${owner}.${member} expects ${expected} (${detail}), but received ${received}.',
                position != null ? position.file : null,
                position != null ? position.line : -1,
                position != null ? position.column : -1,
                currentClass, currentFunction, member,
                position != null ? position.source : null
            ).report();
        }
        for (index in 0...argumentTypes.length) {
            var expectedType = parameters[index].type;
            var actualType = argumentTypes[index];
            var expectedBaseType = stripGeneric(expectedType);
            var isKnownType = isBuiltInType(expectedBaseType) || classMembers.exists(expectedBaseType);
            if (isKnownType && !isCompatible(expectedType, actualType)) {
                new CompilerError(
                    'Argument ${index + 1} of ${owner}.${member} expects ${expectedType}, got ${actualType}.',
                    position != null ? position.file : null,
                    position != null ? position.line : -1,
                    position != null ? position.column : -1,
                    currentClass, currentFunction, member,
                    position != null ? position.source : null
                ).report();
            }
        }
    }

    public function check(ast:Array<Statement>) {
        ast = ClassInjection.merge(ast);
        predeclareClassMembers(ast);
        for (stmt in ast) {
            switch (stmt) {
                case SClass(name, parent, body, typeParams):
                    if (!classMembers.exists(name)) classMembers.set(name, new Map());
                    functionSignatures.set(name, new Map());
                    if (parent != null) {
                        classParents.set(name, parent);
                        if (classMembers.exists(parent)) {
                            for (key in classMembers.get(parent).keys()) {
                                classMembers.get(name).set(key, classMembers.get(parent).get(key));
                                globals.set(name + "." + key, classMembers.get(parent).get(key));
                            }
                            if (functionSignatures.exists(parent)) {
                                for (fname in functionSignatures.get(parent).keys()) {
                                    functionSignatures.get(name).set(fname, functionSignatures.get(parent).get(fname));
                                }
                            }
                        }
                    }
                    for (s in body) {
                        switch (s) {
                            case SFunction(fname, params, retType, _, _, _, _, _, _, _, _):
                                var sigs = functionSignatures.get(name);
                                sigs.set(fname, {params: params, retType: retType});
                            default:
                        }
                    }
                case SExternClass(name, _, body):
                    if (!classMembers.exists(name)) classMembers.set(name, new Map());
                    functionSignatures.set(name, new Map());
                    for (s in body) {
                        switch (s) {
                            case SFunction(fname, params, retType, _, _, _, _, _, _, _, _):
                                var sigs = functionSignatures.get(name);
                                sigs.set(fname, {params: params, retType: retType});
                            default:
                        }
                    }
                default:
            }
        }
        for (stmt in ast) {
            checkRecovering(stmt);
        }
    }

    function checkRecovering(stmt:Statement):Void {
        var savedClass = currentClass;
        var savedFunction = currentFunction;
        var savedLocals = locals;
        try { checkStatement(stmt); } catch (e:CompilerError) {
            currentClass = savedClass;
            currentFunction = savedFunction;
            locals = savedLocals;
        }
    }

    function checkStatement(stmt:Statement) {
        switch (stmt) {
            case SClass(name, parent, body, typeParams):
                if (parent != null && !classMembers.exists(parent)) {
                    new CompilerError(
                        'Undefined parent class ${parent}',
                        null, -1, -1, currentClass, currentFunction
                    ).report();
                }
                currentClass = name;
                for (s in body) checkRecovering(s);
                currentClass = null;
            case SExternClass(name, include, body):
                globals.set(name, "class");
                currentClass = name;
                for (s in body) checkRecovering(s);
                currentClass = null;
            case SImport(path):
                // Imports are handled during compilation, no type checking needed
            case SContinue:
                // loop control is validated by the compiler during generation
            case SBreak:
                // loop control is validated by the compiler during generation
            case SFunction(name, params, retType, body, isPublic, isStatic, isPrivate, isOverride, typeParams, isExtern, nativeName):
                if (currentClass != null) {
                    var members = classMembers.get(currentClass);
                    if (members == null) {
                        members = new Map();
                        classMembers.set(currentClass, members);
                    }
                    members.set(name, "function");
                }
                if (isExtern) {
                    for (p in params) if (p.defaultValue != null) throw "Native optional parameters are not supported";
                    return;
                }
                if (isOverride) {
                    var parent = classParents.get(currentClass);
                    if (parent == null) {
                        new CompilerError(
                            'Cannot override function ${name} in class ${currentClass} because it has no parent class',
                            null, -1, -1, currentClass, name
                        ).report();
                    } else {
                        var parentSigs = functionSignatures.get(parent);
                        if (parentSigs == null || !parentSigs.exists(name)) {
                            new CompilerError(
                                'Cannot override function ${name} in class ${currentClass} because parent class ${parent} does not have this function',
                                null, -1, -1, currentClass, name
                            ).report();
                        } else {
                            var parentSig = parentSigs.get(name);
                            if (parentSig.retType != retType) {
                                new CompilerError(
                                    'Override function ${name} must have the same return type as parent',
                                    null, -1, -1, currentClass, name
                                ).report();
                            }
                            if (parentSig.params.length != params.length) {
                                new CompilerError(
                                    'Override function ${name} must have the same number of parameters as parent',
                                    null, -1, -1, currentClass, name
                                ).report();
                            } else {
                                for (i in 0...params.length) {
                                    if (parentSig.params[i].type != params[i].type) {
                                        new CompilerError(
                                            'Override function ${name} parameter ${i} must have the same type as parent',
                                            null, -1, -1, currentClass, name
                                        ).report();
                                    }
                                }
                            }
                        }
                    }
                }
                currentFunction = name;
                locals = new Map();
                if (classTypeParams.exists(currentClass)) {
                    for (ctp in classTypeParams.get(currentClass)) locals.set(ctp, "dyn");
                }
                for (tp in typeParams) locals.set(tp, "dyn");
                checkParameters(params, isExtern);
                for (s in body) checkRecovering(s);
                currentFunction = null;
            case SVarDecl(name, type, value, _, _, _):
                var baseType = type != null ? stripGeneric(type) : null;
                var isClassTypeParam = false;
                if (currentClass != null && classTypeParams.exists(currentClass)) {
                    isClassTypeParam = classTypeParams.get(currentClass).contains(baseType);
                }
                if (type != null && !isBuiltInType(baseType) && !classMembers.exists(baseType) && !isClassTypeParam) {
                    new CompilerError(
                        'Undefined class ${type}',
                        null, -1, -1, currentClass, currentFunction
                    ).report();
                }
                var inferredType = type;
                if (value != null) {
                    var valueType = checkExpr(value);
                    if (type != null && !isCompatible(type, valueType) && type != "dyn") {
                        new CompilerError(
                            'Cannot assign ${valueType} to ${type}',
                            null, -1, -1, currentClass, currentFunction
                        ).report();
                    } else if (type == null) {
                        inferredType = valueType;
                    }
                }
                if (currentFunction != null) {
                    locals.set(name, inferredType != null ? inferredType : "unknown");
                } else if (currentClass != null) {
                    var members = classMembers.get(currentClass);
                    if (members != null) members.set(name, inferredType != null ? inferredType : "unknown");
                    globals.set(currentClass + "." + name, inferredType != null ? inferredType : "unknown");
                }
            case SAssign(name, value):
                var valueType = checkExpr(value);
                var varType = if (locals.exists(name)) locals.get(name) else globals.get(currentClass + "." + name);
                if (varType != null && !isCompatibleArrayType(varType, valueType) && varType != "dyn") {
                    new CompilerError(
                        'Cannot assign ${valueType} to ${varType}',
                        null, -1, -1, currentClass, currentFunction
                    ).report();
                }
            case SExpr(expr): checkExpr(expr);
            case SCompoundAssign(expr, op, value):
                checkStatement(SAssignExpr(expr, EBinOp(expr, op, value)));
            case SAssignExpr(expr, value):
                var valueType = checkExpr(value);
                switch (expr) {
                    case EIdentifier(name):
                        var varType = if (locals.exists(name)) locals.get(name) else globals.get(currentClass + "." + name);
                        if (varType != null && !isCompatible(varType, valueType) && varType != "dyn") {
                            new CompilerError(
                                'Cannot assign ${valueType} to ${varType}',
                                null, -1, -1, currentClass, currentFunction
                            ).report();
                        }
                    case EArrayAccess(array, index):
                        var arrayType = checkExpr(array);
                        var indexType = checkExpr(index);
                        if (MapType.isMap(arrayType)) {
                            var p = MapType.parts(arrayType);
                            if (!isCompatible(p[0],indexType) || !isCompatible(p[1],valueType)) mapError("Invalid map assignment");
                            return;
                        }
                        if (!["int", "float", "str", "bool"].contains(indexType)) {
                            new CompilerError(
                                'Array index must be int, float, str, or bool, got ${indexType}',
                                null, -1, -1, currentClass, currentFunction
                            ).report();
                        }
                        if (arrayType.startsWith("array")) {
                            var elementType = getElementType(arrayType);
                            if (elementType != "dyn" && !isCompatibleType(elementType, valueType)) {
                                new CompilerError(
                                    'Cannot assign ${valueType} to array element of type ${elementType}',
                                    null, -1, -1, currentClass, currentFunction
                                ).report();
                            }
                        } else {
                            new CompilerError(
                                'Cannot assign to index of type ${arrayType}',
                                null, -1, -1, currentClass, currentFunction
                            ).report();
                        }
                    case EMemberAccess(_, _, _):
                        var targetType = checkExpr(expr);
                        if (!isCompatible(targetType, valueType)) new CompilerError("Incompatible field assignment", null, -1, -1, currentClass, currentFunction).report();
                    default:
                        new CompilerError("Invalid assignment target", null, -1, -1, currentClass, currentFunction).report();
                }
            case SReturn(expr):
                if (expr != null) checkExpr(expr);
            case SBlock(stmts):
                for (s in stmts) checkRecovering(s);
            case SIf(condition, thenBranch, elseBranch):
                var condType = checkExpr(condition);
                if (condType != "bool") new CompilerError(
                    'If condition must be bool, got ${condType}',
                    null, -1, -1, currentClass, currentFunction
                ).report();
                checkStatement(thenBranch);
                if (elseBranch != null) checkStatement(elseBranch);
            case SWhile(condition, body):
                var condType = checkExpr(condition);
                if (condType != "bool") new CompilerError(
                    'While condition must be bool, got ${condType}',
                    null, -1, -1, currentClass, currentFunction
                ).report();
                checkStatement(body);
            case SFor(init, condition, update, body):
                checkStatement(init);
                var condType = checkExpr(condition);
                if (condType != "bool") new CompilerError(
                    'For loop condition must be bool, got ${condType}',
                    null, -1, -1, currentClass, currentFunction
                ).report();
                checkStatement(update);
                checkStatement(body);
            case SForIn(varName, arrayExpr, body):
                var arrayType = checkExpr(arrayExpr);
                if (!arrayType.startsWith("array") && !MapType.isMap(arrayType)) {
                    new CompilerError(
                        'For-in loop requires array type, got ${arrayType}',
                        null, -1, -1, currentClass, currentFunction
                    ).report();
                }
                var elementType = getElementType(arrayType);
                locals.set(varName, elementType);
                checkStatement(body);
                locals.remove(varName);
            case SCall(func, args):
                checkExpr(ECall(func,args));
            default:
        }
    }

    function checkParameters(params:Array<Parameter>, native:Bool):Void {
        var optional = false;
        for (p in params) {
            if (p.defaultValue != null) {
                optional = true;
                if (!isCompatible(p.type, checkExpr(p.defaultValue))) throw "Invalid default value for " + p.name;
            } else if (optional) throw "Required parameter after optional parameter: " + p.name;
            locals.set(p.name,p.type);
        }
    }
    function checkCallback(t:String, args:Array<String>):String {
        var sig = CallbackType.split(t);
        if (sig.types.length != args.length) throw "Callback argument count mismatch";
        for (i in 0...args.length) if (!isCompatible(sig.types[i],args[i])) throw "Callback argument type mismatch";
        return sig.ret;
    }
    function checkExpr(expr:Expr):String {
        return switch (expr) {
            case ELambda(params, ret, body):
                var saved = locals; locals = saved.copy();
                checkParameters(params, false);
                for (s in body) checkRecovering(s);
                locals = saved;
                CallbackType.make([for (p in params) p.type], ret);
            case EUpdate(target, delta, prefix):
                var t = checkExpr(target);
                if (!["int", "float", "dyn"].contains(t))
                    new CompilerError("Increment/decrement requires a numeric target", null, -1, -1, currentClass, currentFunction).report();
                checkStatement(SAssignExpr(target, EBinOp(target, delta > 0 ? "+" : "-", EInt(1))));
                t;
            case EInt(_): "int";
            case EFloat(_): "float";
            case EString(_): "str";
            case EBool(_): "bool";

            case EIdentifier(name):
                if (locals.exists(name)) return locals.get(name);
                if (globals.exists(name)) return globals.get(name);
                if (currentClass != null) {
                    var className = currentClass;
                    while (className != null) {
                        var key = className + "." + name;
                        if (globals.exists(key)) return globals.get(key);
                        className = classParents.get(className);
                    }
                    if (builtIns.exists(name)) return builtIns.get(name);
                    if (classMembers.exists(name)) return name;
                    new CompilerError('Undefined variable ${name}', null, -1, -1, currentClass, currentFunction).report();
                    return "unknown";
                }
                if (builtIns.exists(name)) return builtIns.get(name);
                if (classMembers.exists(name)) return name;
                new CompilerError('Undefined variable ${name}', null, -1, -1, currentClass, currentFunction).report();
                return "unknown";

            case EBinOp(left, op, right):
                var leftType = checkExpr(left);
                var rightType = checkExpr(right);
                if (leftType != rightType && leftType != "dyn" && rightType != "dyn" && !(leftType == "int" && rightType == "float") && !(leftType == "float" && rightType == "int") && !(op == "+" && (leftType == "str" || rightType == "str"))) {
                    new CompilerError('Type mismatch in binary operation: ${leftType} ${op} ${rightType}', null, -1, -1, currentClass, currentFunction).report();
                }
                if (op == "+") {
                    if (leftType == "str" || rightType == "str") {
                        "str";
                    } else if (leftType == "int" || leftType == "float" || leftType == "dyn" || rightType == "int" || rightType == "float" || rightType == "dyn") {
                        if (leftType == "float" || rightType == "float") "float" else "int";
                    } else {
                        new CompilerError('Invalid operation ${op} on type ${leftType}', null, -1, -1, currentClass, currentFunction).report();
                        "unknown";
                    }
                } else if (op == "-" || op == "*" || op == "/" || op == "%") {
                    if (leftType == "int" || leftType == "float" || leftType == "dyn") {
                        if (leftType == "float" || rightType == "float") "float" else "int";
                    } else {
                        new CompilerError('Invalid operation ${op} on type ${leftType}', null, -1, -1, currentClass, currentFunction).report();
                        "unknown";
                    }
                } else if (["<", ">", "<=", ">=", "==", "!="].contains(op)) {
                    "bool";
                } else if (["and", "or", "xor"].contains(op)) {
                    if (leftType != "bool" || rightType != "bool") {
                        new CompilerError('Logical operation ${op} requires bool operands, got ${leftType} and ${rightType}', null, -1, -1, currentClass, currentFunction).report();
                    }
                    "bool";
                } else "unknown";

            case ECall(func, args):
                var argumentTypes:Array<String> = [];
                for (argument in args) argumentTypes.push(checkExpr(argument));

                var typed = StructJson.target(func);
                if (typed != null) {
                    var base = typed.type;
                    while (StringTools.startsWith(base,"array<")) base = getElementType(base);
                    if (!classMembers.exists("Json") || !classMembers.exists(base) || !classMembers.get(base).exists("__struct_schema") || argumentTypes.length != 1 || argumentTypes[0] != "str")
                        new CompilerError("Typed Json requires an imported Json, a struct type and one str argument",null,-1,-1,currentClass,currentFunction).report();
                    return typed.type;
                }
                switch (func) {
                    case EIdentifier(name):
                        if (name == "call_native") {
                            new CompilerError("call_native() was removed; declare an extern fn instead", null, -1, -1, currentClass, currentFunction).report();
                            return "unknown";
                        }
                        var funcType = checkExpr(func);
                        if (CallbackType.isCallback(funcType)) return checkCallback(funcType, argumentTypes);
                        if (funcType == "unknown" && currentClass != null) {
                            var t = getFunctionType(currentClass, name);
                            if (t != null) funcType = t;
                        }
                        funcType != null ? funcType : "void";
                    case EMemberAccess(obj, member, position):
                        var receiverType = checkExpr(obj);
                        if (MapType.isMap(receiverType)) {
                            var sig = MapType.signature(receiverType,member);
                            if (sig == null) { mapError("Unknown map method: " + member); return "unknown"; }
                            if (sig.args.length != argumentTypes.length) mapError("Wrong map method arity");
                            else for (i in 0...sig.args.length) if (!isCompatible(sig.args[i],argumentTypes[i])) mapError("Invalid map argument");
                            return sig.ret;
                        }
                        var className = stripGeneric(receiverType);
                        switch (obj) {
                            case EIdentifier(name):
                                if (classMembers.exists(name)) className = name;
                            default:
                        }
                        var functionInfo = findFunctionSignature(className, member);
                        if (functionInfo != null) {
                            checkCallArguments(functionInfo.owner, member, functionInfo.signature, argumentTypes, position);
                            functionInfo.signature.retType;
                        } else if (className == "str" && stringMethodSignature(member) != null) {
                            var signature = stringMethodSignature(member);
                            checkCallArguments("str", member, signature, argumentTypes, position);
                            signature.retType;
                        } else {
                            var fieldType = getMemberType(className, member);
                            if (CallbackType.isCallback(fieldType)) return checkCallback(fieldType, argumentTypes);
                            if (fieldType != null) {
                                new CompilerError(
                                    'Member "${member}" on type "${receiverType}" is a field, not a method.',
                                    position.file, position.line, position.column,
                                    currentClass, currentFunction, member, position.source
                                ).report();
                            } else {
                                reportUnknownMember(receiverType, member, availableMembers(className), "method", position);
                            }
                            "unknown";
                        }
                    default:
                        checkExpr(func);
                        "unknown";
                }

            case EMemberAccess(obj, member, position):
                var objType = checkExpr(obj);
                var cls = stripGeneric(objType);

                switch (obj) {
                    case EIdentifier(name):
                        if (classMembers.exists(name)) {
                            cls = name;
                        }
                    default:
                }

                var stringSignature = cls == "str" ? stringMethodSignature(member) : null;
                if (stringSignature != null) {
                    return stringSignature.retType;
                }

                var functionInfo = findFunctionSignature(cls, member);
                if (functionInfo != null) {
                    return functionInfo.signature.retType;
                }

                var fieldType = getMemberType(cls, member);
                if (fieldType != null) return fieldType;

                if (cls != null && cls.startsWith("array") && member == "length") return "int";

                reportUnknownMember(objType, member, availableMembers(cls), "member", position);
                "unknown";

            case ENew(className, args):
                var types = [for (arg in args) checkExpr(arg)];
                var sigs = functionSignatures.get(className);
                if (sigs != null && sigs.exists("new")) checkCallArguments(className,"new",sigs.get("new"),types);
                className;

            case EMap(keys, values):
                var k = keys.length == 0 ? "dyn" : checkExpr(keys[0]);
                var v = values.length == 0 ? "dyn" : checkExpr(values[0]);
                for (i in 0...keys.length) {
                    var kt = checkExpr(keys[i]); var vt = checkExpr(values[i]);
                    if (!["str","int","bool"].contains(kt) || kt != k || vt != v) mapError("Map literal requires homogeneous keys and values");
                }
                "map<"+k+","+v+">";
            case EArray(elements):
                for (e in elements) checkExpr(e);
                inferArrayType(elements);

            case EArrayAccess(array, index):
                var arrayType = checkExpr(array);
                var indexType = checkExpr(index);
                if (MapType.isMap(arrayType)) {
                    var p = MapType.parts(arrayType);
                    if (!isCompatible(p[0],indexType)) mapError("Invalid map key type");
                    return p[1];
                }
                if (!["int","float","str","bool"].contains(indexType)) {
                    new CompilerError('Array index must be int, float, str, or bool, got ${indexType}', null, -1, -1, currentClass, currentFunction).report();
                }
                if (arrayType.startsWith("array")) getElementType(arrayType) else {
                    new CompilerError('Cannot index into type ${arrayType}', null, -1, -1, currentClass, currentFunction).report();
                    "unknown";
                }

            case EThis: currentClass;
        }
    }
}
