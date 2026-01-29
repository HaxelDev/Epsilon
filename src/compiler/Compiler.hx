package compiler;

import core.ByteCode;
import compiler.Expr;
import haxe.io.Bytes;
import haxe.io.BytesOutput;

class Compiler {
    var output:BytesOutput;
    var nextAddr:Int = 0;

    var variables:Map<String, Int>;
    var functions:Map<String, Int>;

    var jumpPatches:Array<{ pos:Int, target:Int }>;
    var callPatches:Array<{ pos:Int, name:String }>;

    var hasMainClass:Bool = false;
    var mainFuncAddr:Int = -1;
    var mainDefinedIn:String = null;

    var currentClass:String = null;
    var currentFunction:String = null;

    var classFields:Map<String, Map<String, Int>>;

    public function new() {
        output = new BytesOutput();

        variables = new Map();
        functions = new Map();

        jumpPatches = [];
        callPatches = [];

        classFields = new Map();
    }

    public function compile(ast:Array<Statement>):ByteCode {
        predeclareFunctions(ast);

        for (stmt in ast) {
            switch (stmt) {
                case SClass(className, body):
                    compileClass(className, body);
                default:
            }
        }
    
        if (mainFuncAddr == -1) {
            var err = new CompilerError(
                "No main():Void function found",
                null, -1, -1
            );
            err.report();
        }

        output.writeByte(0x05);
        output.writeInt32(mainFuncAddr);
        output.writeByte(0x00);

        patchJumps();
        patchCalls();

        return new ByteCode(output.getBytes());
    }

    function compileClass(name:String, body:Array<Statement>) {
        currentClass = name;
        var fields = new Map<String, Int>();
        classFields.set(name, fields);

        for (s in body) {
            switch (s) {
                case SVarDecl(vname, vtype, value):
                    if (!fields.exists(vname)) {
                        fields.set(vname, nextAddr++);
                    }
                    genExpr(value);
                    output.writeByte(0x06);
                    output.writeByte(fields.get(vname));
                case SFunction(fname, _, ret, body):
                    currentFunction = fname;
                    if (fname == "main") {
                        if (ret != "Void") {
                            var err = new CompilerError("Function main() must return Void", null, -1, -1, currentClass, currentFunction);
                            err.report();
                        }
                    }
                    genStatement(s);
                    if (fname == "main") mainFuncAddr = functions.get(fname);
                default:
                    var err = new CompilerError(
                        "Executable code is not allowed at class level",
                        null, -1, -1,
                        currentClass,
                        null
                    );
                    err.report();
            }
        }
    }

    function predeclareFunctions(ast:Array<Statement>) {
        for (stmt in ast) {
            switch (stmt) {
                case SClass(_, body):
                    for (s in body) {
                        switch (s) {
                            case SFunction(name, _, _, _):
                                if (!functions.exists(name))
                                    functions.set(name, -1);
                            default:
                        }
                    }
                default:
            }
        }
    }

    function patchJumps() {
        for (patch in jumpPatches) {
            var pos = patch.pos;
            var target = patch.target;
            var bytes = output.getBytes();
            bytes.setInt32(pos, target);
        }
    }

    function patchCalls() {
        var bytes = output.getBytes();
        for (p in callPatches) {
            if (!functions.exists(p.name) || functions.get(p.name) < 0) {
                var err = new CompilerError(
                    'Undefined function ${p.name}()',
                    null, -1, -1,
                    currentClass,
                    currentFunction
                );
                err.report();
            }
            bytes.setInt32(p.pos, functions.get(p.name));
        }
    }

    function genStatement(stmt:Statement) {
        switch (stmt) {
            case SVarDecl(name, type, value):
                genExpr(value);
                if (!variables.exists(name)) {
                    variables.set(name, nextAddr++);
                }
                output.writeByte(0x06);
                output.writeByte(variables.get(name));
            case SCall(funcName, args):
                if (funcName == "print" && args.length == 1) {
                    genExpr(args[0]);
                    output.writeByte(0x04);
                } else {
                    if (!functions.exists(funcName)) {
                        var suggestion = closestFunction(funcName);
                        var msg = 'Undefined function ${funcName}()';
                        if (suggestion != null)
                            msg += ', did you mean ${suggestion}()?';

                        var err = new CompilerError(
                            msg,
                            null,
                            -1,
                            -1,
                            currentClass,
                            currentFunction
                        );
                        err.report();
                    }

                    for (arg in args) genExpr(arg);

                    output.writeByte(0x05);
                    var callPos = output.length;
                    output.writeInt32(0);

                    callPatches.push({
                        pos: callPos,
                        name: funcName
                    });
                }
            case SFunction(name, _, _, body):
                output.writeByte(0x08);
                var jmpPos = output.length;
                output.writeInt32(0);

                var funcAddr = output.length;
                functions.set(name, funcAddr);

                if (name == "main")
                    mainFuncAddr = funcAddr;

                for (s in body)
                    genStatement(s);

                output.writeByte(0x09);

                jumpPatches.push({ pos: jmpPos, target: output.length });
            case SReturn(expr):
                if (expr != null) genExpr(expr);
                output.writeByte(0x0B);
            default:
        }
    }

    function genExpr(expr:Expr) {
        switch (expr) {
            case EInt(v):
                output.writeByte(0x01);
                output.writeInt32(v);
            case EIdentifier(name):
                var addr:Int = -1;
                if (variables.exists(name)) {
                    addr = variables.get(name);
                } else if (currentClass != null && classFields.get(currentClass) != null
                        && classFields.get(currentClass).exists(name)) {
                    addr = classFields.get(currentClass).get(name);
                }

                if (addr != -1) {
                    output.writeByte(0x07);
                    output.writeByte(addr);
                } else {
                    var suggestion = closestVar(name);
                    var msg = 'Undefined variable ${name}';
                    if (suggestion != null)
                        msg += ', did you mean ${suggestion}?';
                    throw new CompilerError(
                        msg,
                        null, -1, -1,
                        currentClass,
                        currentFunction
                    );
                }
            case ECall(funcName, args):
                if (!functions.exists(funcName)) {
                    var suggestion = closestFunction(funcName);
                    var msg = 'Undefined function ${funcName}()';
                    if (suggestion != null)
                        msg += ', did you mean ${suggestion}()?';

                    var err = new CompilerError(
                        msg,
                        null,
                        -1,
                        -1,
                        currentClass,
                        currentFunction
                    );
                    err.report();
                }
                for (arg in args) genExpr(arg);

                output.writeByte(0x05);
                var callPos = output.length;
                output.writeInt32(0);

                callPatches.push({
                    pos: callPos,
                    name: funcName
                });
            case EBinOp(left, op, right):
                genExpr(left);
                genExpr(right);

                if (op == "+") output.writeByte(0x02);
                else if (op == "-") output.writeByte(0x03);
            case EString(v):
                var bytes = haxe.io.Bytes.ofString(v);
                output.writeByte(0x0A);
                output.writeInt32(bytes.length);
                output.write(bytes);
        }
    }

    function closestVar(name:String):String {
        var best:String = null;
        var bestScore = 999;
        for (v in variables.keys()) {
            var d = levenshtein(v, name);
            if (d < bestScore && d <= 2) {
                bestScore = d;
                best = v;
            }
        }
        return best;
    }

    function closestFunction(name:String):String {
        var best:String = null;
        var bestScore = 999;
        for (f in functions.keys()) {
            var d = levenshtein(f, name);
            if (d < bestScore && d <= 2) {
                bestScore = d;
                best = f;
            }
        }
        return best;
    }

    static function levenshtein(a:String, b:String):Int {
        var la = a.length;
        var lb = b.length;

        if (la == 0) return lb;
        if (lb == 0) return la;

        var prev = new Array<Int>();
        var curr = new Array<Int>();

        for (j in 0...lb + 1)
            prev[j] = j;

        for (i in 1...la + 1) {
            curr[0] = i;
            for (j in 1...lb + 1) {
                var cost = a.charAt(i - 1) == b.charAt(j - 1) ? 0 : 1;
                curr[j] = Std.int(Math.min(
                    Math.min(curr[j - 1] + 1, prev[j] + 1),
                    prev[j - 1] + cost
                ));
            }
            var tmp = prev;
            prev = curr;
            curr = tmp;
        }

        return prev[lb];
    }
}
