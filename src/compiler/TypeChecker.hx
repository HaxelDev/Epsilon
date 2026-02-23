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
    var functionSignatures:Map<String, Map<String, {params:Array<{name:String, type:String}>, retType:String}>> = new Map();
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
                default:
            }
        }
    }

    function getElementType(arrayType:String):String {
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
        if (t == null) return t;
        var idx = t.indexOf('<');
        if (idx == -1) return t;
        return t.substring(0, idx);
    }

    function isBuiltInType(type:String):Bool {
        return ["int", "float", "str", "bool", "void", "dyn"].contains(type) || type.startsWith("array");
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

    public function check(ast:Array<Statement>) {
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
                            case SFunction(fname, params, retType, _, _, _, _, _, _):
                                var sigs = functionSignatures.get(name);
                                sigs.set(fname, {params: params, retType: retType});
                            default:
                        }
                    }
                default:
            }
        }
        for (stmt in ast) {
            checkStatement(stmt);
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
                for (s in body) checkStatement(s);
                currentClass = null;
            case SFunction(name, params, retType, body, isPublic, isStatic, isPrivate, isOverride, typeParams):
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
                for (param in params) locals.set(param.name, param.type);
                for (s in body) checkStatement(s);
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
                    default:
                }
            case SReturn(expr):
                if (expr != null) checkExpr(expr);
            case SBlock(stmts):
                for (s in stmts) checkStatement(s);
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
            case SCall(func, args):
                checkExpr(func);
                for (arg in args) checkExpr(arg);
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
                if (leftType != rightType && leftType != "dyn" && rightType != "dyn" && !(leftType == "int" && rightType == "float") && !(leftType == "float" && rightType == "int")) {
                    new CompilerError('Type mismatch in binary operation: ${leftType} ${op} ${rightType}', null, -1, -1, currentClass, currentFunction).report();
                }
                if (op == "+" || op == "-" || op == "*" || op == "/") {
                    if (leftType == "int" || leftType == "float" || leftType == "dyn") {
                        if (leftType == "float" || rightType == "float") "float" else "int";
                    } else {
                        new CompilerError('Invalid operation ${op} on type ${leftType}', null, -1, -1, currentClass, currentFunction).report();
                        "unknown";
                    }
                } else if (["<", ">", "<=", ">=", "==", "!="].contains(op)) {
                    "bool";
                } else "unknown";

            case ECall(func, args):
                var funcType = checkExpr(func);
                for (arg in args) checkExpr(arg);
            
                switch (func) {
                    case EIdentifier(name):
                        if (funcType == "unknown" && currentClass != null) {
                            var t = getFunctionType(currentClass, name);
                            if (t != null) funcType = t;
                        }
                    default:
                }
            
                funcType != null ? funcType : "void";

            case EMemberAccess(obj, member):
                var objType = checkExpr(obj);
                var cls = stripGeneric(objType);
                while (cls != null) {
                    if (classMembers.exists(cls) && classMembers.get(cls).exists(member)) {
                        return classMembers.get(cls).get(member);
                    }
                    if (functionSignatures.exists(cls) && functionSignatures.get(cls).exists(member)) {
                        return functionSignatures.get(cls).get(member).retType;
                    }
                    cls = classParents.get(cls);
                }
                new CompilerError('Undefined field ${member} in ${objType}', null, -1, -1, currentClass, currentFunction).report();
                "unknown";

            case ENew(className, args):
                for (arg in args) checkExpr(arg);
                className;

            case EArray(elements):
                for (e in elements) checkExpr(e);
                inferArrayType(elements);

            case EArrayAccess(array, index):
                var arrayType = checkExpr(array);
                var indexType = checkExpr(index);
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
