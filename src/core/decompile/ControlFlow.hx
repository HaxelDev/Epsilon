package core.decompile;

import core.decompile.Expressions.Span;
import haxe.ds.IntMap;

typedef Structure = {
    var start:Int;
    var condition:Int;
    var body:Int;
    var thenEnd:Int;
    var elseStart:Int;
    var end:Int;
    var tail:Int;
    var kind:String;
    var children:Array<Structure>;
    var expr:String;
}

// Conservative recognizer for compiler-emitted single-entry regions.
// Unknown, crossing or irreducible branches remain explicit gotos.
class ControlFlow {
    var analysis:ProgramAnalysis;
    var expressions:Expressions;
    var incoming:IntMap<Array<Int>> = new IntMap();
    var budget:Int = 0;
    public var shapes(default, null):IntMap<Structure> = new IntMap();
    public var consumed(default, null):IntMap<Bool> = new IntMap();

    public function new(analysis:ProgramAnalysis, expressions:Expressions) {
        this.analysis = analysis;
        this.expressions = expressions;
        for (i in analysis.program.instructions) if (i.op == "JMP" || i.op == "JMP_IF_FALSE") {
            var target:Int = i.args[0];
            if (!incoming.exists(target)) incoming.set(target, []);
            incoming.get(target).push(i.pc);
        }
    }

    public function plan(start:Int, end:Int, enabled:Bool):Void {
        shapes = new IntMap();
        consumed = new IntMap();
        // Bound speculative analysis even for crafted input.
        budget = 1000000;
        if (!enabled) return;
        var pc = start;
        while (pc < end && budget > 0) {
            var shape = recognize(pc, end, 0);
            if (shape != null) {
                record(shape);
                pc = shape.end;
            } else {
                var i = analysis.byPc.get(pc);
                if (i == null) break;
                // Don't plan inside a separately rendered function or callback.
                var child = analysis.routines.get(i.end);
                if (child != null && child.skip == pc && child.end <= end &&
                    child.address > start) pc = child.end;
                else pc = i.end;
            }
        }
    }

    function record(s:Structure):Void {
        shapes.set(s.start, s);
        consumed.set(s.condition, true);
        if (s.tail >= 0) consumed.set(s.tail, true);
        for (child in s.children) record(child);
    }

    public function needsLabel(pc:Int, ignore:Int = -1):Bool {
        var sources = incoming.get(pc);
        if (sources == null) return false;
        for (source in sources) if (source != ignore && !consumed.exists(source)) return true;
        return false;
    }

    function condition(start:Int, limit:Int):Null<Span> {
        var result = expressions.scan(start,limit,true);
        return result != null && result.condition >= 0 ? result : null;
    }

    function singleEntry(start:Int, end:Int):Bool {
        var pc = start;
        while (pc < end) {
            if (--budget < 0) return false;
            var i = analysis.byPc.get(pc);
            if (i == null || i.end > end) return false;
            if (pc != start) {
                if (analysis.routines.exists(pc)) return false;
                var sources = incoming.get(pc);
                if (sources != null)
                    for (source in sources) if (source < start || source >= end) return false;
            }
            pc = i.end;
        }
        return pc == end;
    }

    function body(start:Int, end:Int, depth:Int, children:Array<Structure>):Bool {
        var pc = start;
        while (pc < end) {
            if (--budget < 0 || analysis.routines.exists(pc)) return false;
            var i = analysis.byPc.get(pc);
            if (i == null || i.end > end) return false;
            var child = recognize(pc, end, depth);
            if (child != null) {
                children.push(child);
                pc = child.end;
            } else {
                if (i.op == "JMP" || i.op == "JMP_IF_FALSE" || i.op == "HALT") return false;
                pc = i.end;
            }
        }
        return pc == end;
    }

    function recognize(start:Int, limit:Int, depth:Int):Null<Structure> {
        if (depth >= 32 || budget <= 0) return null;
        var c = condition(start, limit);
        if (c == null) return null;
        var target:Int = analysis.byPc.get(c.condition).args[0];
        if (target < c.end || target > limit || target - start > 262144) return null;
        var tail = analysis.byPc.get(target - 5);
        var s:Structure = {start:start, condition:c.condition, body:c.end, thenEnd:target,
            elseStart:-1, end:target, tail:-1, kind:"if", children:[], expr:c.text};

        if (tail != null && tail.pc >= c.end && tail.op == "JMP" && tail.end == target) {
            var jump:Int = tail.args[0];
            if (jump == start) {
                s.kind = "while";
                s.tail = tail.pc;
                s.thenEnd = tail.pc;
            } else if (jump > target && jump <= limit && jump - start <= 262144) {
                s.kind = "if";
                s.tail = tail.pc;
                s.thenEnd = tail.pc;
                s.elseStart = target;
                s.end = jump;
            }
        }

        if (!singleEntry(start, s.end)) return null;
        if (!body(s.body, s.thenEnd, depth + 1, s.children)) return null;
        if (s.elseStart >= 0 && !body(s.elseStart, s.end, depth + 1, s.children)) return null;
        return s;
    }
}
