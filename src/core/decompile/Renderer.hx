package core.decompile;

import core.decompile.BytecodeReader.Instruction;
import core.decompile.ControlFlow.Structure;
import core.decompile.ProgramAnalysis.Routine;
import haxe.ds.IntMap;
using StringTools;

class Renderer {
    var analysis:ProgramAnalysis;
    var output:StringBuf;
    var stack:Array<String> = [];
    var routine:Null<Routine>;
    var temp:Int = 0;
    var showLocations:Bool;
    var flat:Bool;
    var depth:Int = 1;
    var flow:ControlFlow;
    var expressions:Expressions;
    var declarations:Declarations;
    var classes:Bool;
    var skipped:IntMap<Routine> = new IntMap();

    public function new(analysis:ProgramAnalysis, showLocations:Bool = false, flat:Bool = false, classes:Bool = false) {
        this.analysis = analysis;
        this.showLocations = showLocations;
        this.flat = flat;
        this.classes = classes;
        this.declarations = new Declarations(analysis);
        this.expressions = new Expressions(analysis);
        this.flow = new ControlFlow(analysis,expressions);
        for (r in analysis.routines) if (r.skip >= 0) skipped.set(r.skip,r);
    }

    static function quote(v:Dynamic):String return haxe.Json.stringify(v);

    static function symbol(v:String):String {
        return ~/^[A-Za-z_][A-Za-z0-9_.]*$/.match(v) ? v : "[" + quote(v) + "]";
    }

    static function member(obj:String, key:String):String {
        if (key.startsWith('"')) {
            try {
                var name:String = cast haxe.Json.parse(key);
                if (~/^[A-Za-z_][A-Za-z0-9_]*$/.match(name)) return receiver(obj) + "." + name;
            } catch (_:Dynamic) {}
        }
        return "field(" + obj + ", " + key + ")";
    }

    static function receiver(obj:String):String {
        return ~/^[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)*$/.match(obj) ? obj : "(" + obj + ")";
    }

    function line(s:String):Void {
        for (_ in 0...depth) output.add("    ");
        output.add(s + "\n");
    }

    function label(pc:Int):Void {
        output.add(ProgramAnalysis.label(pc) + ":\n");
    }

    function location(pc:Int):Void {
        if (!showLocations || !analysis.debugAt.exists(pc)) return;
        for (loc in analysis.debugAt.get(pc)) {
            var file = Reflect.field(loc, "file");
            var n = Reflect.field(loc, "line");
            line("// source " + quote(file) + ":" + quote(n));
        }
    }

    function local(slot:Int):String {
        if (routine != null && routine.names.exists(slot)) return routine.names.get(slot);
        return "local_" + slot;
    }

    function variable():String { return "__dec_" + (temp++); }

    function bind(expr:String):String {
        var name = variable();
        line("var " + name + " = " + expr + ";");
        return name;
    }

    function pop():String {
        return stack.length == 0 ? bind("vm_pop()") : stack.pop();
    }

    function args(count:Int):Array<String> {
        var result:Array<String> = [];
        for (_ in 0...count) result.push(pop());
        result.reverse();
        return result;
    }

    // The expression stack may not be carried symbolically through a branch or
    // unknown call. Transfer it to the explicit VM stack instead.
    function flush():Void {
        for (expr in stack) line("vm_push(" + expr + ");");
        stack = [];
    }

    function statement(expr:String):Void {
        flush();
        line(expr + ";");
    }

    function binary(op:String):Void {
        var b = pop();
        var a = pop();
        stack.push("(" + a + " " + op + " " + b + ")");
    }

    function direct(ins:Instruction):Void {
        var address:Int = ins.args[0];
        var count:Int = ins.args[1];
        var argc:Int = ins.op == "CALL_ARGS" ? ins.args[2] : 0;
        var offset:Int = ins.op == "CALL_ARGS" ? ins.args[3] : 0;
        var target = analysis.routines.get(address);
        var values = args(argc);
        flush();
        var name = symbol(analysis.routineName(address));
        var constructor = offset == 1 && target != null && target.name.indexOf(".") == -1;
        var expr = (constructor ? "new " : "") + name + "(" + values.join(", ") + ")";
        if (target == null || target.returns == "unknown" || (offset != 0 && !constructor)) {
            line("vm_call(" + ProgramAnalysis.label(address) + ", " + count + ", " + offset +
                ", [" + values.join(", ") + "]); // " + name);
        } else if (target.returns == "void") line(expr + ";");
        else stack.push(bind(expr));
    }

    function instruction(ins:Instruction):Void {
        switch (ins.op) {
            case "PUSH_INT", "PUSH_BOOL", "PUSH_STRING": stack.push(quote(ins.args[0]));
            case "PUSH_FLOAT":
                var f:Float = ins.args[0];
                var s = Std.string(f);
                if (Math.isNaN(f)) s = "NaN";
                else if (!Math.isFinite(f)) s = f < 0 ? "-Infinity" : "Infinity";
                else if (s.indexOf(".") < 0 && s.toLowerCase().indexOf("e") < 0) s += ".0";
                stack.push(s);
            case "PUSH_NULL": stack.push("null");
            case "LOAD": stack.push(local(ins.args[0]));
            case "STORE":
                var value = pop();
                statement(local(ins.args[0]) + " = " + value);
            case "LOAD_GLOBAL": stack.push("global(" + quote(ins.args[0]) + ")");
            case "STORE_GLOBAL":
                var value = pop();
                statement("global(" + quote(ins.args[0]) + ") = " + value);
            case "ADD": binary("+");
            case "SUB": binary("-");
            case "MUL": binary("*");
            case "DIV": binary("/");
            case "MOD": binary("%");
            case "LT": binary("<");
            case "GT": binary(">");
            case "LE": binary("<=");
            case "GE": binary(">=");
            case "EQ": binary("==");
            case "NE": binary("!=");
            case "AND": binary("&&");
            case "OR": binary("||");
            case "XOR": binary("xor");
            case "PRINT":
                var value = pop();
                statement("println(" + value + ")");
            case "PUSH_ARRAY":
                var count:Int = ins.args[0];
                if (count > 4096) { statement("vm_build_array(" + count + ")"); }
                else stack.push("[" + args(count).join(", ") + "]");
            case "PUSH_MAP":
                var count:Int = ins.args[0];
                if (count > 4096) statement("vm_build_map(" + count + ")");
                else {
                    var values = args(count * 2);
                    var pairs:Array<String> = [];
                    for (i in 0...count) pairs.push(values[i * 2] + ": " + values[i * 2 + 1]);
                    stack.push("{" + pairs.join(", ") + "}");
                }
            case "PUSH_OBJECT": stack.push("object()");
            case "LOAD_FIELD":
                var key = pop();
                var obj = pop();
                stack.push(member(obj, key));
            case "STORE_FIELD":
                var value = pop(); var key = pop(); var obj = pop();
                statement(member(obj, key) + " = " + value);
            case "ARRAY_GET":
                var index = pop(); var arr = pop();
                stack.push(receiver(arr) + "[" + index + "]");
            case "ARRAY_SET":
                var value = pop(); var index = pop(); var arr = pop();
                flush();
                var a = bind(arr);
                line(a + "[" + index + "] = " + value + ";");
                stack.push(a); // ARRAY_SET pushes the array/map back, not the assigned value.
            case "DUP":
                var value = pop();
                flush();
                var copy = bind(value);
                stack.push(copy);
                stack.push(copy);
            case "POP":
                var value = pop();
                statement("discard(" + value + ")");
            case "CALL", "CALL_ARGS": direct(ins);
            case "CALL_NATIVE":
                var name = pop();
                var values = args(ins.args[0]);
                flush();
                stack.push(bind("native(" + name + ", [" + values.join(", ") + "])"));
            case "CALL_MEMBER":
                var values = args(ins.args[0]);
                var key = pop();
                var obj = pop();
                // Dynamic dispatch can return a value or void. Do not invent stack effects.
                statement("vm_call_member(" + obj + ", " + key + ", [" + values.join(", ") + "])");
            case "MAKE_CALLBACK":
                var address:Int = ins.args[0];
                flush();
                stack.push(bind("callback(" + symbol(analysis.routineName(address)) + ", locals=" +
                    ins.args[1] + ", captures=" + ins.args[2] + ", arity=" + ins.args[3] + ")"));
            case "CALL_CALLBACK":
                var values = args(ins.args[0]);
                var cb = pop();
                statement("vm_call_callback(" + cb + ", [" + values.join(", ") + "])");
            case "JMP": statement("goto " + ProgramAnalysis.label(ins.args[0]));
            case "JMP_IF_FALSE":
                var condition = pop();
                statement("if (!(" + condition + ")) goto " + ProgramAnalysis.label(ins.args[0]));
            case "RETVAL":
                var value = pop();
                statement("return " + value);
            case "RET": statement("return");
            case "HALT": statement("halt()");
            case "STORE_FUNC_INFO":
                statement("register_function(" + quote(ins.args[0]) + ", " +
                    ProgramAnalysis.label(ins.args[1]) + ", " + ins.args[2] + ")");
            default: throw "Missing rendering for " + ins.op;
        }
    }

    function region(start:Int, end:Int, owner:Null<Routine>, indent:Int = 1):Void {
        routine = owner;
        stack = [];
        depth = indent;
        expressions.prepare(owner);
        flow.plan(start, end, !flat);
        expressions.budget = 2000000;
        range(start, end, start);
        if (flow.needsLabel(end,owner != null && !flat ? owner.skip : -1)) label(end);
    }

    function structure(s:Structure, root:Int):Void {
        flush();
        var pc = s.start;
        while (pc < s.condition) {
            var i = analysis.byPc.get(pc);
            location(pc);
            pc = i.end;
        }
        location(s.condition);
        var condition = s.expr;
        // The recognizer certifies that the condition leaves one operand.
        // Keep its evaluation inside the while header.
        var expr = condition.startsWith("(") && condition.endsWith(")") ? condition : "(" + condition + ")";
        line(s.kind + " " + expr + " {");
        depth++;
        range(s.body, s.thenEnd, root);
        if (s.tail >= 0) location(s.tail);
        depth--;
        if (s.elseStart >= 0) {
            line("} else {");
            depth++;
            range(s.elseStart, s.end, root);
            depth--;
        }
        line("}");
    }

    function range(start:Int, end:Int, root:Int):Void {
        var pc = start;
        while (pc < end) {
            var ins = analysis.byPc.get(pc);
            if (ins == null) throw "Missing instruction at " + pc;
            if (analysis.labels.exists(pc) || analysis.routines.exists(pc)) {
                flush();
                if (flow.needsLabel(pc) || (flat && analysis.routines.exists(pc))) label(pc);
            }
            var shape = flow.shapes.get(pc);
            if (shape != null && shape.end <= end) {
                structure(shape, root);
                pc = shape.end;
                continue;
            }
            if (!flat && stack.length == 0) {
                var span = expressions.scan(pc,end);
                if (span != null) {
                    var at = pc;
                    while (at < span.end) {
                        location(at);
                        at = analysis.byPc.get(at).end;
                    }
                    if (span.condition >= 0) {
                        var target:Int = analysis.byPc.get(span.condition).args[0];
                        line("if (!(" + span.text + ")) goto " + ProgramAnalysis.label(target) + ";");
                    } else line(span.text + ";");
                    pc = span.end;
                    continue;
                }
            }
            location(pc);
            var child = skipped.get(pc);
            if (child != null && child.end <= end && child.address > root) {
                // A function definition is skipped during sequential execution.
                flush();
                line("// routine " + symbol(child.name) + " defined separately");
                pc = child.end;
                continue;
            }
            var next = analysis.byPc.get(ins.end);
            if (ins.op == "PUSH_STRING" && next != null && next.end <= end &&
                next.op == "STORE_GLOBAL" && next.args[0] == "__epsilon_reflection__" &&
                !analysis.labels.exists(next.pc) && !analysis.routines.exists(next.pc)) {
                flush();
                line("install_reflection_metadata(/* see --info or --asm */);");
                pc = next.end;
                continue;
            }
            instruction(ins);
            pc = ins.end;
        }
        flush();
    }

    function renderRoutine(r:Routine,grouped:Bool = false):Void {
        depth = grouped ? 1 : 0;
        var signature = flat ? null : declarations.signature(r,grouped);
        var name = grouped ? r.name.substr(r.name.indexOf(".")+1) : r.name;
        line(signature != null ? signature : "fn " + symbol(name) + "(/* " +
            (r.count < 0 ? "unknown" : Std.string(r.count)) + " local slots; return: " + r.returns + " */) {");
        depth++;
        expressions.prepare(r);
        if (r.callback) line("// callback captures " + r.captures + " slots, arity " + r.arity);
        var slots = [for (n in r.names.keys()) n];
        for (n in expressions.classes.keys()) if (slots.indexOf(n) < 0) slots.push(n);
        slots.sort(function(a,b) return a-b);
        for (n in slots) {
            var cls = expressions.classes.get(n);
            line("// slot " + n + " = " + expressions.local(n) +
                (cls != null && !flat ? " : " + cls + " (inferred constructor type)" : ""));
        }
        region(r.address,r.end,r,depth);
        depth = grouped ? 1 : 0;
        line("}");
        output.add("\n");
    }

    public function pseudo(?filter:String):String {
        output = new StringBuf();
        temp = 0;
        depth = 1;
        output.add("// Epsilon decompiler - bytecode v" + analysis.program.version + "\n");
        output.add("// PSEUDOCODE: not directly compilable. Names/types are partial; locals can be slots.\n");
        output.add("// Balanced expressions are recovered conservatively; unresolved branches retain labels.\n");
        output.add("// Imports are suggestions from debug paths, not original source directives.\n\n");
        var selected:Array<Routine> = [];
        for (r in analysis.ordered()) {
            if (r.end < 0) continue;
            if (filter != null && r.name != filter &&
                !(filter.endsWith(".*") && (r.name.startsWith(filter.substr(0,filter.length-1)) ||
                (classes && r.name == filter.substr(0,filter.length-2))))) continue;
            selected.push(r);
        }
        if (filter != null && selected.length == 0) throw "No matching recoverable routine: " + filter;
        if (!flat) for (name in declarations.imports(selected)) output.add("// suggested import " + name + ";\n");
        if (classes) {
            var groups = new Map<String,Array<Routine>>();
            var order:Array<String> = [];
            var loose:Array<Routine> = [];
            for (r in selected) {
                var cls = declarations.owner(r);
                if (cls == null) loose.push(r);
                else {
                    if (!groups.exists(cls)) { groups.set(cls,[]); order.push(cls); }
                    groups.get(cls).push(r);
                }
            }
            for (cls in order) {
                output.add(declarations.classHeader(cls) + "\n");
                depth = 1;
                for (field in declarations.fields(cls)) line(field);
                output.add("\n");
                for (r in groups.get(cls)) renderRoutine(r,true);
                output.add("}\n\n");
            }
            for (r in loose) renderRoutine(r);
        } else for (r in selected) renderRoutine(r);
        if (filter == null) {
            output.add("fn __bootstrap() {\n");
            region(0,analysis.program.code.length,null);
            output.add("}\n");
        }
        return output.toString();
    }

    public function assembly():String {
        output = new StringBuf();
        depth = 1;
        output.add("; Epsilon bytecode v" + analysis.program.version + "\n");
        for (ins in analysis.program.instructions) {
            var r = analysis.routines.get(ins.pc);
            if (r != null) output.add("\n; function " + symbol(r.name) + " (locals=" + r.count + ")\n");
            if (analysis.labels.exists(ins.pc) || r != null) label(ins.pc);
            location(ins.pc);
            var operands:Array<String> = [];
            for (idx in 0...ins.args.length) {
                var value = ins.args[idx];
                var address = (idx == 0 && ["JMP","JMP_IF_FALSE","CALL","CALL_ARGS","MAKE_CALLBACK"].indexOf(ins.op) >= 0) ||
                    (idx == 1 && ins.op == "STORE_FUNC_INFO");
                if (address) operands.push(ProgramAnalysis.label(value));
                else if (ins.op == "PUSH_FLOAT") operands.push(Std.string(value));
                else operands.push(quote(value));
            }
            output.add("  " + ProgramAnalysis.hex(ins.pc) + "  " + ins.op.rpad(" ", 18) + operands.join(", ") + "\n");
        }
        if (analysis.labels.exists(analysis.program.code.length)) label(analysis.program.code.length);
        return output.toString();
    }

    public function info():String {
        var p = analysis.program;
        output = new StringBuf();
        output.add("Epsilon bytecode v" + p.version + "\n");
        output.add("Container: " + (p.embedded ? "embedded (offset " + p.offset + ")" : "raw bytecode") + "\n");
        output.add("Payload: " + p.payload.length + " bytes\nInstructions: " + p.instructions.length +
            " (" + p.code.length + " bytes)\nDebug locations: " + p.debug.length + "\n\n");
        output.add("Functions / callbacks:\n");
        for (r in analysis.ordered())
            output.add("  " + ProgramAnalysis.hex(r.address) + "  " + symbol(r.name) + "  locals=" +
                r.count + "  return=" + r.returns + "\n");
        if (analysis.reflection != null && Reflect.isObject(analysis.reflection)) {
            output.add("\nReflection metadata (as stored, not complete source declarations):\n");
            var classes = Reflect.fields(analysis.reflection);
            classes.sort(Reflect.compare);
            for (cls in classes) {
                var data = Reflect.field(analysis.reflection, cls);
                output.add("  " + quote(cls) + ": " + quote(data) + "\n");
            }
        }
        return output.toString();
    }
}
