package compiler;

import compiler.Expr;

class ClassInjection {
    static function fail(owner:String, message:String):Void {
        new CompilerError(message, null, -1, -1, owner).report();
    }

    static function memberName(s:Statement):String {
        return switch (s) {
            case SVarDecl(n, _, _, _, _, _): n;
            case SFunction(n, _, _, _, _, _, _, _, _, _, _): n;
            default: null;
        };
    }

    public static function merge(ast:Array<Statement>):Array<Statement> {
        var bodies:Map<String, Array<Statement>> = new Map();
        var replaced:Map<String, Bool> = new Map();
        for (s in ast) {
            switch (s) {
                case SClass(n, _, body, _):
                    if (bodies.exists(n)) fail(n, "Duplicate class " + n);
                    bodies.set(n, body.copy());
                default:
            }
        }
        for (s in ast) {
            switch (s) {
                case SClassInjection(owner, additions):
                    if (!bodies.exists(owner)) fail(owner, "Injection target not found: " + owner);
                    var body = bodies.get(owner);
                    for (addition in additions) {
                        var name = memberName(addition);
                        if (name == null || name == "new" || name == "main")
                            fail(owner, "Injection requires a field or ordinary method");
                        var index = -1;
                        for (i in 0...body.length) {
                            if (memberName(body[i]) == name) { index = i; break; }
                        }
                        switch (addition) {
                            case SVarDecl(_, _, _, _, _, _):
                                if (index >= 0) fail(owner, "Duplicate injected field: " + name);
                                body.push(addition);
                            case SFunction(n, params, ret, code, pub, stat, priv, overrideFlag, generics, ext, nativeName):
                                if (ext) fail(owner, "Native methods cannot be injected");
                                if (!overrideFlag) {
                                    if (index >= 0) fail(owner, "Duplicate member: " + name + "; use ovr to replace a method");
                                    body.push(addition);
                                } else {
                                    if (index < 0) fail(owner, "Cannot replace missing method: " + name);
                                    var key = owner + "." + name;
                                    if (replaced.exists(key)) fail(owner, "Multiple replacements of " + name);
                                    switch (body[index]) {
                                        case SFunction(_, oldParams, oldRet, _, oldPub, oldStat, oldPriv, oldOverride, oldGenerics, oldExt, _):
                                            if (oldExt || ret != oldRet || stat != oldStat || pub != oldPub || priv != oldPriv || params.length != oldParams.length || generics.join(",") != oldGenerics.join(","))
                                                fail(owner, "Replacement signature mismatch: " + name);
                                            for (i in 0...params.length) {
                                                if (params[i].type != oldParams[i].type) fail(owner, "Replacement parameter type mismatch: " + name);
                                            }
                                            body[index] = SFunction(n, params, ret, code, pub, stat, priv, oldOverride, generics, false, null);
                                            replaced.set(key, true);
                                        default: fail(owner, "Cannot replace a field: " + name);
                                    }
                                }
                            default: fail(owner, "Invalid injection member");
                        }
                    }
                default:
            }
        }
        var result:Array<Statement> = [];
        for (s in ast) {
            switch (s) {
                case SClass(n, parent, _, generics): result.push(SClass(n, parent, bodies.get(n), generics));
                case SClassInjection(_, _):
                default: result.push(s);
            }
        }
        return result;
    }
}
