#!/usr/bin/env python3
"""Portable, static Epsilon bytecode v1/v2 decompiler. Python 3.10+."""
from __future__ import annotations

import argparse
import json
import math
import re
import struct
import sys
from dataclasses import dataclass, field
from pathlib import Path

MAGIC = b"CBA"
MAX_SIZE = 256 * 1024 * 1024
# Operand codes: i=int32, d=float64, b=uint8, t=bool, s=length-prefixed UTF-8.
OPS = {
    0x00: ("HALT", ""), 0x01: ("PUSH_INT", "i"), 0x02: ("ADD", ""),
    0x03: ("SUB", ""), 0x04: ("MUL", ""), 0x05: ("DIV", ""),
    0x06: ("PRINT", ""), 0x07: ("CALL", "ib"), 0x08: ("STORE", "b"),
    0x09: ("LOAD", "b"), 0x0A: ("JMP", "i"), 0x0B: ("RET", ""),
    0x0C: ("PUSH_STRING", "s"), 0x0D: ("RETVAL", ""), 0x0E: ("CALL_ARGS", "ibbb"),
    0x0F: ("STORE_GLOBAL", "s"), 0x10: ("LOAD_GLOBAL", "s"),
    0x11: ("JMP_IF_FALSE", "i"), 0x12: ("PUSH_FLOAT", "d"),
    0x13: ("PUSH_BOOL", "t"), 0x14: ("LT", ""), 0x15: ("GT", ""),
    0x16: ("LE", ""), 0x17: ("GE", ""), 0x18: ("EQ", ""), 0x19: ("NE", ""),
    0x1A: ("PUSH_NULL", ""), 0x1B: ("CALL_MEMBER", "b"),
    0x1C: ("PUSH_ARRAY", "i"), 0x1D: ("ARRAY_GET", ""), 0x1E: ("ARRAY_SET", ""),
    0x1F: ("LOAD_FIELD", ""), 0x20: ("STORE_FIELD", ""), 0x21: ("PUSH_OBJECT", ""),
    0x22: ("STORE_FUNC_INFO", "sib"), 0x23: ("DUP", ""), 0x24: ("CALL_NATIVE", "b"),
    0x25: ("AND", ""), 0x26: ("OR", ""), 0x27: ("XOR", ""),
    0x28: ("MAKE_CALLBACK", "ibbb"), 0x29: ("CALL_CALLBACK", "b"),
    0x2A: ("MOD", ""), 0x2B: ("POP", ""), 0x2C: ("PUSH_MAP", "i"),
}
JUMPS = {"JMP", "JMP_IF_FALSE"}
DIRECT = {"CALL", "CALL_ARGS"}
TARGETS = JUMPS | DIRECT | {"MAKE_CALLBACK"}
BIN = dict(zip("ADD SUB MUL DIV MOD LT GT LE GE EQ NE AND OR XOR".split(),
               "+ - * / % < > <= >= == != && || xor".split()))


def quote(v):
    return json.dumps(v, ensure_ascii=True)


def label(pc):
    return f"L_{pc:08X}"


def symbol(value):
    return value if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_.]*", value) else f"[{quote(value)}]"


class Reader:
    def __init__(self, data):
        self.data, self.pc = data, 0

    def take(self, n):
        if n < 0 or n > len(self.data) - self.pc:
            raise ValueError(f"Truncated or invalid length at byte {self.pc}: {n}")
        b = self.data[self.pc:self.pc + n]
        self.pc += n
        return b

    def number(self, fmt):
        return struct.unpack("<" + fmt, self.take(struct.calcsize("<" + fmt)))[0]

    def operand(self, kind):
        if kind == "s":
            return self.take(self.number("i")).decode("utf-8", errors="backslashreplace")
        if kind == "t":
            return bool(self.number("B"))
        return self.number({"i": "i", "d": "d", "b": "B"}[kind])


@dataclass
class Instruction:
    pc: int
    end: int
    op: str
    args: tuple


@dataclass
class Program:
    payload: bytes
    version: int
    code: bytes
    debug: list
    offset: int
    embedded: bool
    instructions: list[Instruction]


def decode(code):
    f = Reader(code)
    instructions = []
    while f.pc < len(code):
        pc = f.pc
        opcode = f.number("B")
        if opcode not in OPS:
            raise ValueError(f"Unknown opcode 0x{opcode:02X} at {pc}")
        op, fmt = OPS[opcode]
        args = tuple(f.operand(kind) for kind in fmt)
        instructions.append(Instruction(pc, f.pc, op, args))
    boundaries = {i.pc for i in instructions}
    for i in instructions:
        if i.op in TARGETS and i.args[0] not in boundaries:
            if not (i.op in JUMPS and i.args[0] == len(code)):
                raise ValueError(f"Invalid target {i.args[0]} at {i.pc}")
        if i.op in {"PUSH_ARRAY", "PUSH_MAP"} and not 0 <= i.args[0] <= len(code):
            raise ValueError(f"Invalid collection size at {i.pc}")
    return instructions


def parse(data):
    if len(data) < 9:
        raise ValueError("File is too short")
    if len(data) > MAX_SIZE:
        raise ValueError("Input exceeds 256 MiB limit")
    offset, embedded = 0, not data.startswith(MAGIC)
    if embedded:
        size = struct.unpack_from("<i", data, len(data) - 4)[0]
        if not 9 <= size <= len(data) - 4:
            raise ValueError("Invalid embedded bytecode size")
        offset = len(data) - 4 - size
        payload = data[offset:-4]
    else:
        payload = data
    f = Reader(payload)
    if f.take(3) != MAGIC:
        raise ValueError("No Epsilon bytecode at the executable footer")
    version = f.number("H")
    if version not in (1, 2):
        raise ValueError(f"Unsupported bytecode version: {version}")
    code = f.take(f.number("i"))
    debug = json.loads(f.take(f.number("i"))) if version == 2 else []
    if not isinstance(debug, list) or f.pc != len(payload):
        raise ValueError("Invalid metadata or unexpected trailing bytes")
    return Program(payload, version, code, debug, offset, embedded, decode(code))


@dataclass
class Routine:
    address: int
    name: str
    count: int = -1
    skip: int = -1
    end: int = -1
    captures: int = -1
    arity: int = -1
    returns: str = "unknown"
    names: dict = field(default_factory=dict)


class Analysis:
    def __init__(self, program):
        self.p = program
        self.by_pc = {i.pc: i for i in program.instructions}
        self.labels = {i.args[0] for i in program.instructions if i.op in JUMPS}
        self.debug = {}
        for d in program.debug:
            if isinstance(d, dict) and type(d.get("pc")) is int and d["pc"] in self.by_pc:
                self.debug.setdefault(d["pc"], []).append(d)
        self.routines, self.reflection = {}, None
        names, counts = {}, {}
        prev = None
        for i in program.instructions:
            if i.op == "STORE_FUNC_INFO":
                name, addr, count = i.args
                names[name], counts[name] = addr, count
            if prev and i.op == "STORE_GLOBAL":
                key = i.args[0]
                if key == "__epsilon_reflection__" and prev.op == "PUSH_STRING":
                    try:
                        self.reflection = json.loads(prev.args[0])
                    except ValueError:
                        pass
                if prev.op == "PUSH_INT":
                    if key.endswith(".__addr__"):
                        names[key[:-9]] = prev.args[0]
                    if key.endswith(".__locals__"):
                        counts[key[:-11]] = prev.args[0]
            prev = i
        for name, addr in sorted(names.items()):
            if addr > 0 and addr in self.by_pc:
                self.routines.setdefault(addr, Routine(addr, name, counts.get(name, -1)))
        for i in program.instructions:
            if i.op in DIRECT | {"MAKE_CALLBACK"}:
                addr, count = i.args[:2]
                r = self.routines.setdefault(
                    addr, Routine(addr, ("lambda_" if i.op == "MAKE_CALLBACK" else "sub_") + f"{addr:08X}", count))
                if r.count < 0:
                    r.count = count
                if i.op == "MAKE_CALLBACK":
                    r.captures, r.arity = i.args[2:]
        self.skipped = {}
        for r in self.routines.values():
            guard = self.by_pc.get(r.address - 5)
            if guard and guard.op == "JMP" and guard.end == r.address < guard.args[0]:
                r.skip, r.end = guard.pc, guard.args[0]
                self.skipped[r.skip] = r
        for r in self.routines.values():
            r.returns = self.return_kind(r)
            slots, used, conflicts = {}, {}, set()
            for pc, locations in self.debug.items():
                if not r.address <= pc < r.end:
                    continue
                if any(r.address < o.address <= pc < o.end <= r.end for o in self.routines.values()):
                    continue
                for d in locations:
                    if not isinstance(d.get("slots"), list):
                        continue
                    for slot in d["slots"]:
                        if not isinstance(slot, dict):
                            continue
                        n, s = slot.get("name"), slot.get("slot")
                        if type(s) is not int or not 0 <= s <= 255 or not isinstance(n, str):
                            continue
                        if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", n) or n.startswith(("local_", "__dec_")):
                            continue
                        if s in slots and slots[s] != n:
                            conflicts.add(s)
                        if n in used and used[n] != s:
                            conflicts.update((s, used[n]))
                        slots[s], used[n] = n, s
            r.names = {s: n for s, n in slots.items() if s not in conflicts}

    def ordered(self):
        return sorted(self.routines.values(), key=lambda r: r.address)

    def return_kind(self, r):
        if r.end < 0:
            return "unknown"
        pending, seen, kinds = [r.address], set(), set()
        while pending:
            pc = pending.pop()
            if pc in seen:
                continue
            seen.add(pc)
            if not r.address <= pc < r.end or pc not in self.by_pc:
                kinds.add("unknown")
                continue
            i = self.by_pc[pc]
            if i.op in {"RET", "RETVAL", "HALT"}:
                kinds.add({"RET": "void", "RETVAL": "value", "HALT": "unknown"}[i.op])
            elif i.op == "JMP":
                pending.append(i.args[0])
            elif i.op == "JMP_IF_FALSE":
                pending.extend((i.args[0], i.end))
            else:
                pending.append(i.end)
        return kinds.pop() if len(kinds) == 1 else "unknown"


class Render:
    def __init__(self, a, locations=False):
        self.a, self.locations = a, locations

    def reset(self):
        self.lines, self.stack, self.routine, self.counter = [], [], None, 0

    def add(self, s):
        self.lines.append(s)

    def line(self, s):
        self.add("    " + s)

    def location(self, pc):
        if self.locations:
            for d in self.a.debug.get(pc, []):
                self.line(f"// source {quote(d.get('file'))}:{quote(d.get('line'))}")

    def result(self):
        return "\n".join(self.lines) + "\n"

    def asm(self):
        self.reset()
        self.add(f"; Epsilon bytecode v{self.a.p.version}")
        for i in self.a.p.instructions:
            r = self.a.routines.get(i.pc)
            if r:
                self.add(f"\n; function {symbol(r.name)} (locals={r.count})")
            if r or i.pc in self.a.labels:
                self.add(label(i.pc) + ":")
            self.location(i.pc)
            args = [label(v) if (j == 0 and i.op in TARGETS) or (j == 1 and i.op == "STORE_FUNC_INFO")
                    else quote(v) for j, v in enumerate(i.args)]
            self.add(f"  {i.pc:08X}  {i.op:18s}{', '.join(args)}")
        if len(self.a.p.code) in self.a.labels:
            self.add(label(len(self.a.p.code)) + ":")
        return self.result()

    def info(self):
        self.reset()
        p = self.a.p
        self.add(f"Epsilon bytecode v{p.version}")
        self.add(f"Container: embedded (offset {p.offset})" if p.embedded else "Container: raw bytecode")
        self.add(f"Payload: {len(p.payload)} bytes\nInstructions: {len(p.instructions)} ({len(p.code)} bytes)")
        self.add(f"Debug locations: {len(p.debug)}\n\nFunctions / callbacks:")
        for r in self.a.ordered():
            self.add(f"  {r.address:08X}  {symbol(r.name)}  locals={r.count}  return={r.returns}")
        if isinstance(self.a.reflection, dict):
            self.add("\nReflection metadata (as stored, not complete source declarations):")
            for name, value in sorted(self.a.reflection.items()):
                self.add(f"  {quote(name)}: {quote(value)}")
        return self.result()

    def bind(self, expr):
        name = f"__dec_{self.counter}"
        self.counter += 1
        self.line(f"var {name} = {expr};")
        return name

    def pop(self):
        return self.stack.pop() if self.stack else self.bind("vm_pop()")

    def args(self, n):
        return ", ".join(self.pop_many(n))

    def pop_many(self, n):
        return [self.pop() for _ in range(n)][::-1]

    def flush(self):
        for v in self.stack:
            self.line(f"vm_push({v});")
        self.stack.clear()

    def statement(self, text):
        self.flush()
        self.line(text + ";")

    def local(self, n):
        return self.routine.names.get(n, f"local_{n}") if self.routine else f"local_{n}"

    @staticmethod
    def member(obj, key):
        if key.startswith('"'):
            name = json.loads(key)
            if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", name):
                return f"({obj}).{name}"
        return f"field({obj}, {key})"

    def instruction(self, i):
        op, a = i.op, i.args
        push, pop, stmt = self.stack.append, self.pop, self.statement
        if op in {"PUSH_INT", "PUSH_BOOL", "PUSH_STRING", "PUSH_FLOAT"}:
            v = a[0]
            push(str(v) if isinstance(v, float) and not math.isfinite(v) else quote(v))
        elif op == "PUSH_NULL":
            push("null")
        elif op == "PUSH_OBJECT":
            push("object()")
        elif op in BIN:
            b, x = pop(), pop()
            push(f"({x} {BIN[op]} {b})")
        elif op == "LOAD":
            push(self.local(a[0]))
        elif op == "STORE":
            stmt(f"{self.local(a[0])} = {pop()}")
        elif op == "LOAD_GLOBAL":
            push(f"global({quote(a[0])})")
        elif op == "STORE_GLOBAL":
            stmt(f"global({quote(a[0])}) = {pop()}")
        elif op == "PRINT":
            stmt(f"println({pop()})")
        elif op == "POP":
            stmt(f"discard({pop()})")
        elif op == "DUP":
            value = pop()
            self.flush()
            v = self.bind(value)
            push(v)
            push(v)
        elif op in {"PUSH_ARRAY", "PUSH_MAP"}:
            n = a[0]
            if n > 4096:
                stmt(f"vm_build_{'array' if op == 'PUSH_ARRAY' else 'map'}({n})")
            elif op == "PUSH_ARRAY":
                push(f"[{self.args(n)}]")
            else:
                values = self.pop_many(n * 2)
                push("{" + ", ".join(f"{k}: {v}" for k, v in zip(values[::2], values[1::2])) + "}")
        elif op in {"ARRAY_GET", "LOAD_FIELD"}:
            key, obj = pop(), pop()
            push(f"({obj})[{key}]" if op == "ARRAY_GET" else self.member(obj, key))
        elif op in {"ARRAY_SET", "STORE_FIELD"}:
            val, key, obj = pop(), pop(), pop()
            if op == "ARRAY_SET":
                self.flush()
                arr = self.bind(obj)
                self.line(f"{arr}[{key}] = {val};")
                push(arr)
            else:
                stmt(f"{self.member(obj, key)} = {val}")
        elif op in DIRECT:
            addr, count = a[:2]
            argc, offset = a[2:] if op == "CALL_ARGS" else (0, 0)
            values = self.args(argc)
            self.flush()
            r = self.a.routines.get(addr)
            name = symbol(r.name) if r else label(addr)
            ctor = offset == 1 and r and "." not in r.name
            expr = ("new " if ctor else "") + f"{name}({values})"
            if not r or r.returns == "unknown" or (offset != 0 and not ctor):
                self.line(f"vm_call({label(addr)}, {count}, {offset}, [{values}]); // {name}")
            elif r.returns == "void":
                self.line(expr + ";")
            else:
                push(self.bind(expr))
        elif op == "CALL_NATIVE":
            name, values = pop(), self.args(a[0])
            self.flush()
            push(self.bind(f"native({name}, [{values}])"))
        elif op == "CALL_MEMBER":
            values, key, obj = self.args(a[0]), pop(), pop()
            stmt(f"vm_call_member({obj}, {key}, [{values}])")
        elif op == "MAKE_CALLBACK":
            addr, count, captures, arity = a
            self.flush()
            name = symbol(self.a.routines[addr].name)
            push(self.bind(f"callback({name}, locals={count}, captures={captures}, arity={arity})"))
        elif op == "CALL_CALLBACK":
            values, cb = self.args(a[0]), pop()
            stmt(f"vm_call_callback({cb}, [{values}])")
        elif op == "JMP":
            stmt(f"goto {label(a[0])}")
        elif op == "JMP_IF_FALSE":
            stmt(f"if (!({pop()})) goto {label(a[0])}")
        elif op == "RETVAL":
            stmt(f"return {pop()}")
        elif op == "RET":
            stmt("return")
        elif op == "HALT":
            stmt("halt()")
        elif op == "STORE_FUNC_INFO":
            stmt(f"register_function({quote(a[0])}, {label(a[1])}, {a[2]})")
        else:
            raise ValueError(f"Missing renderer for {op}")

    def region(self, start, end, owner):
        self.routine, self.stack = owner, []
        pc = start
        while pc < end:
            i = self.a.by_pc[pc]
            if pc in self.a.labels or pc in self.a.routines:
                self.flush()
                self.add(label(pc) + ":")
            self.location(pc)
            child = self.a.skipped.get(pc)
            if child and child.end <= end and child.address > start:
                self.flush()
                self.line(f"// routine {symbol(child.name)} defined separately")
                pc = child.end
                continue
            nxt = self.a.by_pc.get(i.end)
            if (i.op == "PUSH_STRING" and nxt and nxt.end <= end and nxt.op == "STORE_GLOBAL"
                    and nxt.args[0] == "__epsilon_reflection__" and nxt.pc not in self.a.labels
                    and nxt.pc not in self.a.routines):
                self.statement("install_reflection_metadata(/* see --info or --asm */)")
                pc = nxt.end
                continue
            self.instruction(i)
            pc = i.end
        self.flush()
        if end in self.a.labels:
            self.add(label(end) + ":")

    def pseudo(self, pattern=None):
        self.reset()
        self.add(f"// Epsilon decompiler preview - bytecode v{self.a.p.version}")
        self.add("// PSEUDOCODE: not directly compilable. Names/types are partial; locals can be slots.")
        self.add("// vm_* operations represent actual VM stack effects; labels preserve control flow.\n")
        matches = 0
        for r in self.a.ordered():
            if r.end < 0 or (pattern and r.name != pattern and
                              not (pattern.endswith(".*") and r.name.startswith(pattern[:-1]))):
                continue
            matches += 1
            self.add(f"fn {symbol(r.name)}(/* {r.count} local slots; return: {r.returns} */) {{")
            if r.captures >= 0:
                self.line(f"// callback captures {r.captures} slots, arity {r.arity}")
            for n, name in sorted(r.names.items()):
                self.line(f"// slot {n} = {name}")
            self.region(r.address, r.end, r)
            self.add("}\n")
        if pattern:
            if not matches:
                raise ValueError(f"No matching recoverable routine: {pattern}")
        else:
            self.add("fn __bootstrap() {")
            self.region(0, len(self.a.p.code), None)
            self.add("}")
        return self.result()


def main(argv=None):
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("input", type=Path)
    cli.add_argument("--out", "-o", type=Path)
    modes = cli.add_mutually_exclusive_group()
    modes.add_argument("--asm", action="store_true")
    modes.add_argument("--info", action="store_true")
    modes.add_argument("--extract", action="store_true")
    cli.add_argument("--locations", action="store_true")
    cli.add_argument("--function", help="Exact name or Class.* (pseudocode only)")
    ns = cli.parse_args(argv)
    try:
        if ns.function and (ns.asm or ns.info or ns.extract):
            raise ValueError("--function only applies to pseudocode")
        if ns.locations and (ns.info or ns.extract):
            raise ValueError("--locations only applies to text listings")
        if ns.input.stat().st_size > MAX_SIZE:
            raise ValueError("Input exceeds 256 MiB limit")
        p = parse(ns.input.read_bytes())
        out = ns.out
        if ns.extract:
            out = out or ns.input.with_suffix(".ebc")
            content = p.payload
        else:
            r = Render(Analysis(p), ns.locations)
            content = (r.asm() if ns.asm else r.info() if ns.info else r.pseudo(ns.function)).encode("utf-8")
        if out is not None:
            with out.open("xb") as f:
                f.write(content)
            print(f"Saved: {out}")
        else:
            sys.stdout.buffer.write(content)
        return 0
    except (OSError, ValueError, UnicodeError, struct.error) as error:
        print(f"Decompile error: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
