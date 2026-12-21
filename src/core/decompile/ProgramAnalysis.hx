package core.decompile;

import core.decompile.BytecodeReader.Program;
import core.decompile.BytecodeReader.Instruction;
import haxe.ds.IntMap;
using StringTools;

typedef Routine = {
    var address:Int;
    var name:String;
    var count:Int;
    var end:Int;
    var skip:Int;
    var callback:Bool;
    var captures:Int;
    var arity:Int;
    var returns:String;
    var names:IntMap<String>;
}

class ProgramAnalysis {
    public var program:Program;
    public var routines:IntMap<Routine> = new IntMap();
    public var byPc:IntMap<Instruction> = new IntMap();
    public var labels:IntMap<Bool> = new IntMap();
    public var debugAt:IntMap<Array<Dynamic>> = new IntMap();
    public var reflection:Dynamic = null;

    public function new(program:Program) {
        this.program = program;
        for (ins in program.instructions) {
            byPc.set(ins.pc, ins);
            switch (ins.op) {
                case "JMP", "JMP_IF_FALSE": labels.set(ins.args[0], true);
                default:
            }
        }
        for (location in program.debug) {
            if (location == null || !Std.isOfType(Reflect.field(location, "pc"), Int)) continue;
            var pc:Int = Reflect.field(location, "pc");
            if (!byPc.exists(pc)) continue;
            if (!debugAt.exists(pc)) debugAt.set(pc, []);
            debugAt.get(pc).push(location);
        }
        var names = new Map<String, Int>();
        var counts = new Map<String, Int>();
        var code = program.instructions;
        for (idx in 0...code.length) {
            var ins = code[idx];
            if (ins.op == "STORE_FUNC_INFO") {
                var name:String = ins.args[0];
                names.set(name, ins.args[1]);
                counts.set(name, ins.args[2]);
            }
            if (idx == 0 || ins.op != "STORE_GLOBAL") continue;
            var prev = code[idx - 1];
            var key:String = ins.args[0];
            if (key == "__epsilon_reflection__" && prev.op == "PUSH_STRING") {
                try { reflection = haxe.Json.parse(prev.args[0]); } catch (_:Dynamic) {}
            }
            if (prev.op != "PUSH_INT") continue;
            if (key.endsWith(".__addr__")) names.set(key.substr(0, key.length - 9), prev.args[0]);
            if (key.endsWith(".__locals__")) counts.set(key.substr(0, key.length - 11), prev.args[0]);
        }
        var sorted = [for (name in names.keys()) name];
        sorted.sort(Reflect.compare);
        for (name in sorted) {
            var addr = names.get(name);
            // Address zero / -1 are extern or unresolved placeholders in Compiler.hx.
            if (addr != null && addr > 0 && byPc.exists(addr))
                register(addr, name, counts.exists(name) ? counts.get(name) : -1, false, -1, -1);
        }
        for (ins in code) switch (ins.op) {
            case "CALL", "CALL_ARGS":
                register(ins.args[0], "sub_" + hex(ins.args[0]), ins.args[1], false, -1, -1);
            case "MAKE_CALLBACK":
                register(ins.args[0], "lambda_" + hex(ins.args[0]), ins.args[1], true, ins.args[2], ins.args[3]);
            default:
        }
        for (routine in routines) {
            var previous = byPc.get(routine.address - 5);
            // Compiler emits JMP over every routine, including lambdas.
            if (previous != null && previous.op == "JMP" && previous.end == routine.address &&
                previous.args[0] > routine.address) {
                routine.skip = previous.pc;
                routine.end = previous.args[0];
            }
        }
        for (routine in routines) {
            routine.returns = returnKind(routine);
            collectNames(routine);
        }
    }

    function register(address:Int, name:String, count:Int, callback:Bool, captures:Int, arity:Int):Void {
        if (!byPc.exists(address)) return;
        var existing = routines.get(address);
        if (existing != null) {
            if (existing.count < 0 && count >= 0) existing.count = count;
            if (callback) { existing.callback = true; existing.captures = captures; existing.arity = arity; }
            return;
        }
        routines.set(address, {address:address, name:name, count:count, end:-1, skip:-1,
            callback:callback, captures:captures, arity:arity, returns:"unknown", names:new IntMap()});
    }

    function returnKind(routine:Routine):String {
        if (routine.end < 0) return "unknown";
        var visited = new IntMap<Bool>();
        var pending = [routine.address];
        var value = false;
        var empty = false;
        var uncertain = false;
        while (pending.length > 0) {
            var pc = pending.pop();
            if (visited.exists(pc)) continue;
            visited.set(pc, true);
            if (pc < routine.address || pc >= routine.end || !byPc.exists(pc)) {
                uncertain = true;
                continue;
            }
            var ins = byPc.get(pc);
            switch (ins.op) {
                case "RETVAL": value = true;
                case "RET": empty = true;
                case "HALT": uncertain = true;
                case "JMP": pending.push(ins.args[0]);
                case "JMP_IF_FALSE": pending.push(ins.args[0]); pending.push(ins.end);
                default: pending.push(ins.end);
            }
        }
        if (uncertain || (value && empty) || (!value && !empty)) return "unknown";
        return value ? "value" : "void";
    }

    function collectNames(r:Routine):Void {
        if (r.end < 0) return;
        var conflicts = new IntMap<Bool>();
        var nameSlots = new Map<String, Int>();
        for (pc in debugAt.keys()) {
            if (pc < r.address || pc >= r.end) continue;
            // Do not attribute nested callback slots to their enclosing routine.
            var nested = false;
            for (other in routines) if (other.address > r.address && other.end > other.address &&
                other.address <= pc && pc < other.end && other.end <= r.end) { nested = true; break; }
            if (nested) continue;
            for (location in debugAt.get(pc)) {
                var slots:Dynamic = Reflect.field(location, "slots");
                if (!Std.isOfType(slots, Array)) continue;
                for (slot in (cast slots:Array<Dynamic>)) {
                    if (slot == null) continue;
                    var n:Dynamic = Reflect.field(slot, "name");
                    var s:Dynamic = Reflect.field(slot, "slot");
                    if (!Std.isOfType(n, String) || !Std.isOfType(s, Int)) continue;
                    var name:String = n;
                    var index:Int = s;
                    if (index < 0 || index > 255 || !(~/^[A-Za-z_][A-Za-z0-9_]*$/.match(name))) continue;
                    if (name.startsWith("__dec_") || name.startsWith("local_")) continue;
                    if (r.names.exists(index) && r.names.get(index) != name) conflicts.set(index, true);
                    if (nameSlots.exists(name) && nameSlots.get(name) != index) {
                        conflicts.set(index, true); conflicts.set(nameSlots.get(name), true);
                    }
                    r.names.set(index, name);
                    nameSlots.set(name,index);
                }
            }
        }
        for (index in conflicts.keys()) r.names.remove(index);
    }

    public function ordered():Array<Routine> {
        var out = [for (r in routines) r];
        out.sort(function(a,b) return a.address - b.address);
        return out;
    }

    public function routineName(address:Int):String {
        var routine = routines.get(address);
        return routine == null ? "sub_" + hex(address) : routine.name;
    }

    public static function hex(address:Int):String return StringTools.hex(address, 8);
    public static function label(address:Int):String return "L_" + hex(address);
}
