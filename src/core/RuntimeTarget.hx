package core;

import haxe.io.Bytes;
import haxe.io.Path;
import sys.FileSystem;
import sys.io.File;
using StringTools;

/** An explicit OS + CPU identifies each native executable and library ABI. */
class RuntimeTarget {
    public static final supported:Array<String> = [
        "windows-x64", "windows-arm64", "linux-x64", "linux-arm64",
        "macos-x64", "macos-arm64"
    ];

    public static function host():String {
        return switch (Sys.systemName()) {
            case "Windows": "windows";
            case "Linux": "linux";
            case "Mac": "macos";
            default: throw "Unsupported host: " + Sys.systemName();
        };
    }

    // Use the CPU of the compiled process, not the physical machine (Rosetta
    // and Windows emulation may run a different CPU ABI).
    #if cpp
    @:functionCode('
#if defined(_M_X64) || defined(__x86_64__)
        return 1;
#elif defined(_M_ARM64) || defined(__aarch64__) || defined(__arm64__)
        return 2;
#else
        return 0;
#endif
')
    static function nativeArch():Int { return 0; }
    #end

    public static function hostArch():String {
        #if cpp
        var arch = switch (nativeArch()) { case 1: "x64"; case 2: "arm64"; default: "unsupported"; };
        #else
        // Haxe eval is used by the pure Haxe regression tests.
        var arch:String;
        if (Sys.systemName() == "Windows") arch = Sys.getEnv("PROCESSOR_ARCHITECTURE");
        else {
            var proc = new sys.io.Process("uname", ["-m"]);
            arch = proc.stdout.readAll().toString().trim();
            var code = proc.exitCode();
            proc.close();
            if (code != 0) throw "Cannot detect CPU architecture";
        }
        #end
        return normalizeArch(arch);
    }

    static function normalizeArch(arch:String):String {
        if (arch == null) throw "Cannot detect CPU architecture";
        return switch (arch.toLowerCase()) {
            case "x86_64", "amd64", "x64": "x64";
            case "aarch64", "arm64": "arm64";
            default: throw "Unsupported CPU: " + arch;
        };
    }

    public static function hostTarget():String return host() + "-" + hostArch();

    public static function os(target:String):String return target.split("-")[0];

    public static function arch(target:String):String {
        var parts = target.split("-");
        if (parts.length != 2) throw "Target needs a CPU: " + target;
        return parts[1];
    }

    public static function isTargetName(name:String):Bool return supported.indexOf(name) >= 0;

    static function normalizeOS(value:String):String {
        return switch (value) {
            case "windows", "win": "windows";
            case "linux": "linux";
            case "macos", "mac", "osx": "macos";
            default: throw "Unknown target OS: " + value;
        };
    }

    /** Legacy OS-only targets remain supported. Foreign OS defaults to x64.
        An explicit runner can select the CPU for legacy OS-only syntax. */
    public static function parse(value:String, ?runner:String):String {
        if (value == null || value.trim() == "" || value.toLowerCase() == "host") return hostTarget();
        var parts = value.toLowerCase().trim().split("-");
        if (parts.length > 2) throw "Unknown target: " + value;
        var platform = normalizeOS(parts[0]);
        if (parts.length == 2) return platform + "-" + normalizeArch(parts[1]);
        if (runner != null && runner != "") {
            var targets = inspectPath(runner);
            var usual = platform + "-" + (platform == host() ? hostArch() : "x64");
            if (targets.indexOf(usual) >= 0) return usual;
            for (target in targets) if (os(target) == platform) return target;
            throw "Runtime does not support OS " + platform + ": " + runner;
        }
        return platform + "-" + (platform == host() ? hostArch() : "x64");
    }

    public static function outputName(output:String, target:String):String {
        if (output == null || output == "") output = "a";
        if (output.endsWith("/") || output.endsWith("\\")) throw "Output must name an executable";
        if (os(target) == "windows") {
            if (!output.toLowerCase().endsWith(".exe")) output += ".exe";
        } else if (output.toLowerCase().endsWith(".exe")) output = output.substr(0, output.length - 4);
        if (Path.withoutDirectory(output) == "") throw "Output must name an executable";
        return output;
    }

    public static function runtimeName(target:String):String return os(target) == "windows" ? "Epsilon.exe" : "Epsilon";

    public static function libraryName(name:String, target:String):String {
        return switch (os(target)) {
            case "windows": name + ".dll";
            case "linux": "lib" + name + ".so";
            case "macos": "lib" + name + ".dylib";
            default: throw "Unsupported library target: " + target;
        };
    }

    public static function select(target:String, explicit:String):String {
        target = parse(target, explicit);
        if (explicit != null && explicit != "") {
            requireTarget(inspectPath(explicit), target, explicit);
            return explicit;
        }
        if (target == hostTarget()) return Sys.programPath();
        var programDir=Path.directory(Sys.programPath());
        var roots = [Sys.getEnv("EPSILON_RUNTIME_DIR"), programDir+"/runtimes"];
        var parent=Path.directory(programDir);
        // Native builds live in <repo>/bin/<target> (older ones in bin/cpp).
        if (Path.withoutDirectory(parent)=="bin") roots.push(Path.directory(parent)+"/runtimes");
        roots.push("runtimes");
        var rejected:Array<String> = [];
        for (root in roots) {
            if (root == null || root == "") continue;
            for (folder in [target, os(target)]) {
                var candidate = Path.join([root, folder, runtimeName(target)]);
                if (!FileSystem.exists(candidate) || FileSystem.isDirectory(candidate)) continue;
                try {
                    requireTarget(inspectPath(candidate), target, candidate);
                    return candidate;
                } catch (e:Dynamic) { rejected.push(Std.string(e)); }
            }
        }
        throw "Missing compatible runtime for " + target + ". Install runtimes/" + target + "/" + runtimeName(target)
            + " or use --runner <path>." + (rejected.length == 0 ? "" : "\n" + rejected.join("\n"));
    }

    static function u16(b:Bytes, p:Int):Int return b.get(p) | (b.get(p+1) << 8);
    static function u32(b:Bytes, p:Int, big:Bool):Int {
        if (!big) return b.getInt32(p);
        return (b.get(p)<<24)|(b.get(p+1)<<16)|(b.get(p+2)<<8)|b.get(p+3);
    }

    static function cpu(machine:Int, x64:Int, arm64:Int):String {
        if (machine == x64) return "x64";
        if (machine == arm64) return "arm64";
        throw "Unsupported executable CPU: " + machine;
    }

    static function requireSize(b:Bytes, p:Int, n:Int):Void {
        if (p < 0 || n < 0 || p > b.length - n) throw "Truncated executable header";
    }

    static function machThin(b:Bytes, p:Int, library:Bool, ?sliceSize:Int):String {
        requireSize(b, p, 32);
        var magic = b.sub(p,4).toHex();
        if (magic != "cffaedfe" && magic != "feedfacf") throw "Expected a 64-bit Mach-O image";
        var big = magic == "feedfacf";
        var kind = u32(b,p+12,big);
        var commandSize=u32(b,p+20,big);
        var limit=sliceSize==null?b.length-p:sliceSize;
        if (commandSize<0 || commandSize>limit-32) throw "Invalid Mach-O load commands";
        if (library ? (kind != 6 && kind != 8) : kind != 2)
            throw "Wrong Mach-O image type";
        return "macos-" + cpu(u32(b,p+4,big), 0x01000007, 0x0100000c);
    }

    /** Inspect image format and CPU, and image type where formats distinguish
        executables from libraries. ELF ET_DYN may also be a PIE executable.
        Universal Mach-O binaries may support more than one CPU. */
    public static function inspect(b:Bytes, library:Bool = false):Array<String> {
        requireSize(b,0,20);
        var magic = b.sub(0,4).toHex();
        if (magic.substr(0,4) == "4d5a") {
            requireSize(b,0,64);
            var pe = b.getInt32(60);
            if (pe < 64) throw "Invalid PE header offset";
            requireSize(b,pe,26);
            if (b.getInt32(pe)!=0x4550) throw "Invalid PE signature";
            var flags = u16(b,pe+22);
            if ((flags & 2)==0 || (((flags & 0x2000)!=0) != library)) throw "Wrong PE image type";
            var optional = u16(b,pe+20);
            if (optional < 112) throw "Truncated PE optional header";
            requireSize(b,pe+24,optional);
            if (u16(b,pe+24)!=0x20b) throw "Expected a 64-bit PE image";
            return ["windows-" + cpu(u16(b,pe+4),0x8664,0xaa64)];
        }
        if (magic == "7f454c46") {
            requireSize(b,0,64);
            if (b.get(4)!=2 || b.get(5)!=1 || b.get(6)!=1) throw "Expected a little-endian 64-bit ELF image";
            if (b.getInt32(20)!=1 || u16(b,52)!=64) throw "Invalid ELF header";
            var kind = u16(b,16);
            if (library ? kind!=3 : (kind!=2 && kind!=3)) throw "Wrong ELF image type";
            return ["linux-" + cpu(u16(b,18),62,183)];
        }
        if (magic == "cffaedfe" || magic == "feedfacf") return [machThin(b,0,library)];
        if (["cafebabe","bebafeca","cafebabf","bfbafeca"].indexOf(magic)>=0) {
            var big = magic == "cafebabe" || magic == "cafebabf";
            var wide = magic == "cafebabf" || magic == "bfbafeca";
            var count = u32(b,4,big);
            var stride = wide ? 32 : 20;
            if (count < 1 || count > 64) throw "Invalid universal Mach-O slice count";
            var tableEnd = 8+count*stride;
            requireSize(b,0,tableEnd);
            var targets:Array<String> = [];
            for (i in 0...count) {
                var p = 8+i*stride;
                var machine = u32(b,p,big);
                if (wide && (u32(b,p+8+(big?0:4),big)!=0 || u32(b,p+16+(big?0:4),big)!=0))
                    throw "Universal image slice exceeds supported file size";
                var offset = u32(b,p+8+(wide && big?4:0),big);
                var size = u32(b,p+(wide?16:12)+(wide && big?4:0),big);
                if (size < 32 || offset < tableEnd) throw "Invalid universal Mach-O slice";
                requireSize(b,offset,size);
                // Ignore older unsupported architectures; validate every supported slice.
                if (machine != 0x01000007 && machine != 0x0100000c) continue;
                var declared = "macos-" + cpu(machine,0x01000007,0x0100000c);
                if (machThin(b,offset,library,size)!=declared) throw "Mach-O slice CPU does not match fat header";
                if (targets.indexOf(declared)<0) targets.push(declared);
            }
            if (targets.length == 0) throw "Universal Mach-O has no supported CPU";
            return targets;
        }
        throw "Unknown native image format; expected PE, ELF or Mach-O";
    }

    public static function detect(b:Bytes):String return os(inspect(b)[0]);

    public static function inspectPath(path:String, library:Bool = false):Array<String> {
        if (!FileSystem.exists(path) || FileSystem.isDirectory(path)) throw "Native image not found: " + path;
        try { return inspect(File.getBytes(path),library); }
        catch(e:Dynamic) { throw "Invalid native image " + path + ": " + Std.string(e); }
    }

    public static function requireTarget(actual:Array<String>, target:String, path:String):Void {
        if (actual.indexOf(target)<0) throw "Native image target mismatch: expected " + target + ", got "
            + actual.join(", ") + " (" + path + ")";
    }

    public static function hasEmbeddedPayload(b:Bytes):Bool {
        if (b.length < 13) return false;
        var length = b.getInt32(b.length - 4);
        if (length < 9 || length > b.length - 4) return false;
        var p = b.length - 4 - length;
        return b.get(p) == 0x43 && b.get(p + 1) == 0x42 && b.get(p + 2) == 0x41;
    }

    public static function makeExecutable(path:String, target:String):Void {
        if (os(target) == "windows" || host() == "windows") return;
        if (Sys.command("chmod",["755",FileSystem.absolutePath(path)])!=0)
            throw "Could not set executable permissions: " + path;
    }
}
