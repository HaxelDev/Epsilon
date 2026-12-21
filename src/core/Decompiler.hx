package core;

import core.decompile.BytecodeReader;
import core.decompile.ProgramAnalysis;
import core.decompile.Renderer;
import core.decompile.SourceRecovery;
import core.decompile.ProjectRecovery;
import haxe.io.Path;
import sys.FileSystem;
import sys.io.File;

class Decompiler {
    public static function help():Void {
        Sys.println("Epsilon Decompiler 0.5.0");
        Sys.println("Usage: epsilon decompile <file.exe|file.ebc> [options]");
        Sys.println("  --out <file>      Write output to a new file (default: stdout)");
        Sys.println("  --project         Recover a project into a new directory (requires --out)");
        Sys.println("  --source-root <path> Original absolute source root (project mode only)");
        Sys.println("  --source          Recover a source candidate for one class");
        Sys.println("  --asm             Full bytecode disassembly");
        Sys.println("  --info            Container, functions and reflection metadata");
        Sys.println("  --extract         Extract original bytecode (default: <input>.ebc)");
        Sys.println("  --function <name> Select routine (or Class.*); source selects whole class");
        Sys.println("  --classes         Group routines by recovered class metadata");
        Sys.println("  --flat            Keep explicit jumps in pseudocode");
        Sys.println("  --locations       Include debug source locations");
        Sys.println("  --help            Show help");
        Sys.println("Default output is Epsilon-like pseudocode, not compilable source.");
    }

    // Optional independent entry point: haxe -cp src --run core.Decompiler ...
    public static function main():Void {
        if (!runCli(Sys.args())) Sys.exit(1);
    }

    public static function runCli(args:Array<String>):Bool {
        if (args.length == 0 || args[0] == "--help" || args[0] == "-h") {
            help();
            return true;
        }
        try {
            var input = args[0];
            var dest:Null<String> = null;
            var mode = "pseudo";
            var locations = false;
            var flat = false;
            var classes = false;
            var filter:Null<String> = null;
            var sourceRoot:Null<String> = null;
            var i = 1;
            while (i < args.length) {
                var arg = args[i++];
                switch (arg) {
                    case "--out", "-o":
                        if (dest != null || i >= args.length) throw "Expected one output filename";
                        dest = args[i++];
                    case "--asm", "--info", "--extract", "--source", "--project":
                        if (mode != "pseudo") throw "Select only one output mode";
                        mode = arg.substr(2);
                    case "--source-root":
                        if (sourceRoot != null || i >= args.length) throw "Expected one original source root";
                        sourceRoot = args[i++];
                    case "--locations": locations = true;
                    case "--flat": flat = true;
                    case "--classes": classes = true;
                    case "--function":
                        if (filter != null || i >= args.length) throw "Expected one function name";
                        filter = args[i++];
                    default: throw "Unknown option: " + arg;
                }
            }
            if (sourceRoot != null && mode != "project") throw "--source-root requires --project";
            if (mode == "project" && dest == null) throw "--project requires --out <new-directory>";
            if (classes && (flat || (mode != "pseudo" && mode != "source"))) throw "--classes requires structured pseudocode";
            if (flat && mode != "pseudo") throw "--flat only applies to pseudocode";
            if (filter != null && mode != "pseudo" && mode != "source") throw "--function only applies to pseudocode or source";
            if (locations && (mode == "extract" || mode == "info")) throw "--locations only applies to text listings";
            var program = BytecodeReader.read(input);
            if (mode == "extract" && dest == null) dest = Path.withoutExtension(input) + ".ebc";
            if (dest != null && FileSystem.exists(dest)) throw "Refusing to overwrite existing file: " + dest;
            if (mode == "extract") {
                File.saveBytes(dest, program.payload);
            } else if (mode == "project") {
                var plan = new ProjectRecovery(new ProgramAnalysis(program),locations).plan(sourceRoot);
                ProjectRecovery.save(plan,dest);
                Sys.println("Recovered " + plan.classes + " classes in " + plan.modules + " modules");
                Sys.println("Entry: " + plan.entry + " (" + plan.main + ")");
                if (plan.packages.length > 0) Sys.println("Global packages: " + plan.packages.join(", "));
                if (plan.unclassified.length > 0) Sys.println("Warning: " + plan.unclassified.length + " unclassified classes; see recovery.json");
                Sys.println("Source candidate: verify with epsilon check and epsilon build.");
            } else {
                var analysis = new ProgramAnalysis(program);
                var renderer = new Renderer(analysis, locations, flat, classes);
                var content = switch (mode) {
                    case "asm": renderer.assembly();
                    case "info": renderer.info();
                    case "source": new SourceRecovery(analysis,locations).recover(filter);
                    default: renderer.pseudo(filter);
                };
                if (dest == null) Sys.print(content); else File.saveContent(dest, content);
            }
            if (dest != null) Sys.println("Saved: " + dest);
            return true;
        } catch (e:Dynamic) {
            Sys.stderr().writeString("Decompile error: " + Std.string(e) + "\n");
            return false;
        }
    }
}
