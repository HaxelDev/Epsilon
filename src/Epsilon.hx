package;

import core.VM;
import core.Builder;
import core.RuntimeTarget;
import core.PackageManager;
import compiler.Lexer;
import compiler.Parser;
import compiler.Compiler;
import compiler.CompilerError;
import compiler.TypeChecker;
import compiler.Expr;

using StringTools;

class Config {
    public var input:String = "";
    public var main:String = "";
    public var out:String = "";
    public var target:String = "";
    public var runner:String = "";
    public var cmd:String = "";
    public var interp:Bool = false;
    public var noJit:Bool = false;
    public var jitStats:Bool = false;
    public var profile:Bool = false;
    public var profileOutput:String = null;
    public var noConsole:Bool = false;
    public var standalone:Bool = false;

    public function new() {}
}

class Epsilon {
    static inline var VERSION = "0.1.0";

    static function showHelp():Void {
        var reset = "\x1b[0m";
        var accent = "\x1b[95m";
        var white = "\x1b[97m";
        var gray = "\x1b[90m";
        var cyan = "\x1b[96m";

        Sys.println("");
        Sys.println(accent + "  _____           _ _             ");
        Sys.println(" | ____|_ __  ___(_) | ___  _ __  ");
        Sys.println(" |  _| | '_ \\/ __| | |/ _ \\| '_ \\ ");
        Sys.println(" | |___| |_) \\__ \\ | | (_) | | | |");
        Sys.println(" |_____| .__/|___/_|_|\\___/|_| |_|");
        Sys.println("       |_|" + reset);
        Sys.println("");

        Sys.println(white + "  Epsilon Programming Language" + reset);
        Sys.println(gray + "  Compiler | Virtual Machine | Package Manager" + reset);
        Sys.println("");

        var section = function(name:String):Void {
            Sys.println(accent + "  " + name + reset);
            Sys.println(gray + "  ----------------------------------------------------------" + reset);
        };

        var option = function(name:String, description:String):Void {
            Sys.println(
                "  " + cyan +
                StringTools.rpad(name, " ", 35) +
                reset + description
            );
        };

        section("USAGE");

        Sys.println("  epsilon <command> [arguments]");
        Sys.println("  epsilon --input <file> --main <class> [options]");
        Sys.println("");

        section("COMPILER");

        option("--input <file>", "Source file (.eps)");
        option("--main <class>", "Program entry class");
        option("--out <file>", "Output executable (default: a or a.exe)");
        option("--target <os[-cpu]>", "host, windows-x64, linux-arm64, macos-arm64, ...");
        option("--runner <file>", "Use a matching Epsilon runtime template");
        option("--interp", "Execute using the Epsilon VM");
        option("--no-jit", "Disable automatic JIT for runtime testing");
        option("--jit-stats", "Show JIT diagnostic statistics");
        option("--profile", "Report function timings and VM memory counters");
        option("--profile-json <file>", "Save a runtime profile as JSON");
        option("--standalone", "Create a portable distribution");
        option("--no-console", "Build a Windows GUI application");
        option("--cmd <command>", "Execute command after compilation");
        option("check <file>", "Perform static type checking");

        Sys.println("");

        section("PROJECT MANAGEMENT");

        option("init [name]", "Initialize a new Epsilon project");
        option("build [--target <target>]", "Build the current project");
        option("platform", "Show the current runtime platform and CPU");
        option("runtime-info <file>", "Inspect supported OS/CPU of a native runner");
        option("run", "Run the current project");

        Sys.println("");

        section("PACKAGE MANAGEMENT");

        option("pkg <command> [arguments]", "Manage libraries and dependencies");
        option("epm <command> [arguments]", "Alias for pkg");
        option("pkg help", "Show all package manager commands");

        Sys.println("");

        section("DECOMPILER");

        option("decompile <file>", "Recover Epsilon pseudocode");
        option("  --asm", "Disassemble bytecode");
        option("  --info", "Inspect bytecode metadata");
        option("  --extract", "Extract embedded bytecode");
        option("  --function <name>", "Decompile a specific function");
        option("  --locations", "Display debug source locations");
        option("  --out <file>", "Save decompiler output");

        Sys.println("");

        section("GENERAL");

        option("help", "Display this help menu");
        option("version", "Display compiler version");

        Sys.println("");
        Sys.println(gray + "  Built for developers." + reset);
        Sys.println("");
    }

    static function showVersion() {
        Sys.println('Epsilon $VERSION');
    }

    static function normalizePath(path:String):String {
        return path.replace("\\", "/");
    }

    static function fileKey(path:String):String {
        var key = normalizePath(sys.FileSystem.fullPath(path));
        return Sys.systemName() == "Windows" ? key.toLowerCase() : key;
    }

    static function directoryOf(path:String):String {
        var trimmed = normalizePath(path);
        var slash = if (trimmed.lastIndexOf("/") > trimmed.lastIndexOf("\\")) trimmed.lastIndexOf("/") else trimmed.lastIndexOf("\\");
        if (slash < 0) return "";
        return trimmed.substring(0, slash);
    }

    static function standardLibraryPath():String {
        var candidates = ["std"];
        var executableDirectory = directoryOf(normalizePath(Sys.programPath()));
        if (executableDirectory.length > 0) {
            candidates.push(executableDirectory + "/std");
            candidates.push(executableDirectory + "/../std");
            candidates.push(executableDirectory + "/../../std");
        }
        for (candidate in candidates) {
            var normalized = normalizePath(candidate);
            if (sys.FileSystem.exists(normalized) && sys.FileSystem.isDirectory(normalized)) return normalized;
        }
        return "std";
    }

    static var usedPackages:Map<String,Bool> = new Map();

    static var sourceRoot:String = "";

    static function moduleExists(path:String):Bool {
        return sys.FileSystem.exists(path) && !sys.FileSystem.isDirectory(path);
    }

    static function findSourceRoot(path:String):String {
        var dir = directoryOf(fileKey(path));
        var fallback = dir;
        while (dir.length > 0) {
            if (haxe.io.Path.withoutDirectory(dir) == "src") return dir;
            var parent = directoryOf(dir);
            if (parent == dir) break;
            dir = parent;
        }
        return fallback;
    }

    static function resolveImportPath(importPath:String, currentDir:String):String {
        var candidate = importPath.replace(".", "/") + ".eps";
        if (importPath.startsWith("std.")) {
            var standardCandidate = standardLibraryPath() + "/" + candidate.substr(4);
            return moduleExists(standardCandidate) ? normalizePath(standardCandidate) : null;
        }
        var candidates:Array<String> = [];
        if (sourceRoot.length > 0) {
            candidates.push(sourceRoot + "/" + candidate);
            if (importPath.startsWith("src.")) candidates.push(sourceRoot + "/" + candidate.substr(4));
        }
        if (currentDir.length > 0) candidates.push(currentDir + "/" + candidate);
        candidates.push(candidate);
        candidates.push(standardLibraryPath() + "/" + candidate);
        for (path in candidates) {
            if (moduleExists(path)) return normalizePath(path);
        }
        var packagePath = PackageManager.resolveImport(importPath);
        if (packagePath != null) {
            usedPackages.set(importPath.split(".")[0], true);
            return packagePath;
        }
        return null;
    }

    static function resolveImports(ast:Array<Dynamic>, currentDir:String, visited:Map<String,Bool>):Array<Dynamic> {
        var result:Array<Dynamic> = [];

        for (stmt in ast) {
            var handled = false;
            var stmtStr = Std.string(stmt);
            if (stmtStr.startsWith("SImport(")) {
                handled = true;
                var path = stmtStr.substring(8, stmtStr.length - 1);
                var importFile = resolveImportPath(path, currentDir);
                if (importFile == null) {
                    try {
                        new CompilerError('Import not found: $path (source root: $sourceRoot)').report();
                    } catch (e:CompilerError) {}
                } else if (!visited.exists(fileKey(importFile))) {
                    visited.set(fileKey(importFile), true);
                    var content = sys.io.File.getContent(importFile);
                    var lexer = new Lexer(content);
                    var tokens = lexer.scan();
                    var parser = new Parser(tokens, content, importFile);
                    var importedAst:Array<Dynamic> = resolveImports(cast parser.parse(), directoryOf(importFile), visited);
                    result = result.concat(importedAst);
                }
            }
            if (!handled) {
                result.push(stmt);
            }
        }

        return result;
    }

    static function prepareProjectAst(filePath:String, compiler:Compiler, ?originalPath:String):Array<Dynamic> {
        var combinedAst:Array<Dynamic> = [];
        var stdPath = standardLibraryPath();
        var visitedImports:Map<String,Bool> = new Map();

        if (!sys.FileSystem.exists(filePath)) {
            Sys.println('Error: file not found: $filePath');
            return null;
        }
        var logicalPath = originalPath != null ? originalPath : filePath;
        sourceRoot = findSourceRoot(logicalPath);
        var entryKey = fileKey(logicalPath);
        visitedImports.set(entryKey, true);
        visitedImports.set(fileKey(filePath), true);

        if (sys.FileSystem.exists(stdPath) && sys.FileSystem.isDirectory(stdPath)) {
            var files = sys.FileSystem.readDirectory(stdPath);
            for (file in files) {
                if (file.endsWith(".eps") && !file.startsWith(".epsilon-lsp-")) {
                    var fullPath = normalizePath(stdPath + "/" + file);
                    if (visitedImports.exists(fileKey(fullPath))) continue;
                    var content = sys.io.File.getContent(fullPath);
                    var lexer = new Lexer(content);
                    var tokens = lexer.scan();
                    var parser = new Parser(tokens, content, fullPath);

                    compiler.isStdContext = true;
                    combinedAst = combinedAst.concat(parser.parse());
                    visitedImports.set(fileKey(fullPath), true);
                }
            }
        }

        if (!sys.FileSystem.exists(filePath)) {
            Sys.println('Error: file not found: $filePath');
            return null;
        }

        var userContent = sys.io.File.getContent(filePath);
        var lexer = new Lexer(userContent);
        var tokens = lexer.scan();
        var parser = new Parser(tokens, userContent, logicalPath);

        compiler.isStdContext = false;
        var userAst = parser.parse();
        combinedAst = combinedAst.concat(userAst);

        combinedAst = resolveImports(combinedAst, directoryOf(logicalPath), visitedImports);

        return combinedAst;
    }

    static function compileToExe(filePath:String, outputPath:String, ?mainClass:String, ?cmd:String, noConsole:Bool = false, standalone:Bool = false, ?target:String, ?runner:String):Bool {
        usedPackages = new Map();
        Sys.println('Compiling project starting from: $filePath');

        var compiler = new Compiler();
        CompilerError.begin();
        var ast = prepareProjectAst(filePath, compiler);
        if (ast == null || CompilerError.count > 0) { CompilerError.finish(); return false; }

        var typeChecker = new TypeChecker();
        try { typeChecker.check(cast ast); } catch (e:CompilerError) {}
        if (!CompilerError.finish()) return false;

        var bc = compiler.compile(cast ast, mainClass);

        try {
            target = RuntimeTarget.parse(target,runner);
            outputPath = RuntimeTarget.outputName(outputPath, target);
            runner = RuntimeTarget.select(target, runner);
            if (noConsole && RuntimeTarget.os(target) != "windows") {
                Sys.println("Note: --no-console is Windows-only; ignored for " + target);
                noConsole = false;
            }
            if (RuntimeTarget.os(target) == "macos") standalone = true;
            Sys.println("Target: " + target);
            if (standalone) outputPath = Builder.bundleStandalone(runner, bc, outputPath, noConsole, [for (name in usedPackages.keys()) name], target);
            else Builder.bundle(runner, bc, outputPath, noConsole, target);
            if (RuntimeTarget.os(target) != "windows" && RuntimeTarget.host() == "windows")
                Sys.println("On the destination OS, run chmod +x on the executable.");
            Sys.println('Successfully compiled to: $outputPath');
            if (cmd != null && cmd.length > 0) {
                var exitCode = Sys.command(cmd);
                if (exitCode != 0) {
                    Sys.println('Command failed with exit code: $exitCode');
                    return false;
                }
            }
            return true;
        } catch (e:Dynamic) {
            Sys.println('Build error: $e');
            return false;
        }
    }

    static function checkFile(filePath:String, ?originalPath:String):Bool {
        var compiler = new Compiler();
        CompilerError.begin();
        var ast = prepareProjectAst(filePath, compiler, originalPath);
        if (ast == null || CompilerError.count > 0) { CompilerError.finish(); return false; }

        var typeChecker = new TypeChecker();
        try { typeChecker.check(cast ast); } catch (e:CompilerError) {}
        if (!CompilerError.finish()) return false;

        Sys.println('Type checking passed for project: $filePath');
        return true;
    }

    static function runFile(filePath:String, ?mainClass:String, ?cmd:String, noJit:Bool = false, jitStats:Bool = false, profile:Bool = false, ?profileOutput:String) {
        var compiler = new Compiler();
        CompilerError.begin();
        var ast = prepareProjectAst(filePath, compiler);
        if (ast == null || CompilerError.count > 0) { CompilerError.finish(); Sys.exit(1); return; }

        var typeChecker = new TypeChecker();
        try { typeChecker.check(cast ast); } catch (e:CompilerError) {}
        if (!CompilerError.finish()) { Sys.exit(1); return; }

        var bc = compiler.compile(cast ast, mainClass);

        var vm = new VM();
        vm.jitEnabled = vm.jitEnabled && !noJit;
        vm.jitStats = vm.jitStats || jitStats;
        vm.profileEnabled = vm.profileEnabled || profile;
        if (profileOutput!=null) vm.profileOutput=profileOutput;
        vm.run(bc);

        if (cmd != null && cmd.length > 0) {
            Sys.command(cmd);
        }
    }

    static function profileOptions(args:Array<String>):{enabled:Bool,output:String} {
        var enabled=false;
        var output:String=null;
        var i=0;
        while (i<args.length) {
            var arg=args[i++];
            if (arg=="--profile") enabled=true;
            else if (arg=="--profile-json") {
                if (i>=args.length || args[i]=="" || args[i].startsWith("--"))
                    throw "Missing path for --profile-json";
                output=args[i++];
                enabled=true;
            } else if (arg=="--input" || arg=="--main" || arg=="--out" ||
                arg=="--target" || arg=="--runner" || arg=="--cmd" ||
                arg=="--function" || arg=="--source") {
                // Don't interpret a string-valued option's argument as a flag.
                i++;
            }
        }
        return {enabled:enabled,output:output};
    }

    static function runProject(args:Array<String>):Void {
        var manifest = PackageManager.loadProjectManifest();
        if (manifest == null) {
            Sys.println('Error: epsilon.json not found or invalid. Run "epsilon init" first.');
            return;
        }
        var entry = Reflect.field(manifest, "entry");
        var mainClass = Reflect.field(manifest, "main");
        if (!Std.isOfType(entry, String) || !Std.isOfType(mainClass, String)) {
            Sys.println('Error: epsilon.json must define string fields "entry" and "main".');
            return;
        }
        var profile=profileOptions(args);
        runFile(normalizePath(cast entry), cast mainClass, null,
            args.indexOf("--no-jit") >= 0, args.indexOf("--jit-stats") >= 0,
            profile.enabled,profile.output);
    }

    static function buildProject(args:Array<String>):Void {
        var manifest = PackageManager.loadProjectManifest();
        if (manifest == null) {
            Sys.println('Error: epsilon.json not found or invalid. Run "epsilon init" first.');
            return;
        }
        var entry = Reflect.field(manifest, "entry");
        var mainClass = Reflect.field(manifest, "main");
        var output = Reflect.field(manifest, "out");
        if (!Std.isOfType(entry, String) || !Std.isOfType(mainClass, String)) {
            Sys.println('Error: epsilon.json must define string fields "entry" and "main".');
            return;
        }
        var outputPath:String = Std.isOfType(output, String) ? cast output : "";
        var target = Reflect.field(manifest, "target");
        var runner = Reflect.field(manifest, "runner");
        var cfg = new Config();
        cfg.target = Std.isOfType(target, String) ? cast target : "";
        cfg.runner = Std.isOfType(runner, String) ? cast runner : "";
        cfg.out = outputPath;
        cfg.noConsole = Reflect.field(manifest, "noConsole") == true;
        cfg.standalone = Reflect.field(manifest, "standalone") == true;
        var i = 0;
        while (i < args.length) {
            var arg = args[i++];
            switch (arg) {
                case "--target", "--runner", "--out":
                    if (i >= args.length || args[i].startsWith("--")) {
                        Sys.stderr().writeString("Missing value for " + arg + "\n");
                        Sys.exit(1);
                        return;
                    }
                    var value = args[i++];
                    switch (arg) {
                        case "--target": cfg.target = value;
                        case "--runner": cfg.runner = value;
                        case "--out": cfg.out = value;
                    }
                case "--standalone": cfg.standalone = true;
                case "--no-console": cfg.noConsole = true;
                default:
                    Sys.stderr().writeString("Unknown build option: " + arg + "\n");
                    Sys.exit(1);
                    return;
            }
        }
        if (!compileToExe(normalizePath(cast entry), normalizePath(cfg.out), cast mainClass, null,
            cfg.noConsole, cfg.standalone, cfg.target, cfg.runner)) Sys.exit(1);
    }

    static function parseConfigFile(filePath:String):Config {
        var config = new Config();
        if (!sys.FileSystem.exists(filePath)) {
            Sys.println('Error: config file not found: $filePath');
            return null;
        }
        try {
            var content = sys.io.File.getContent(filePath);
            var lines = content.split("\n");
            for (line in lines) {
                line = line.trim();
                if (line.length == 0 || line.charAt(0) == "#") continue;
                var parts = line.split(" ");
                var i = 0;
                while (i < parts.length) {
                    var part = parts[i].trim();
                    if (part.length == 0) { i++; continue; }
                    if (part == "--input" && i + 1 < parts.length) config.input = parts[++i];
                    else if (part == "--main" && i + 1 < parts.length) config.main = parts[++i];
                    else if (part == "--out" && i + 1 < parts.length) config.out = parts[++i];
                    else if (part == "--target" && i + 1 < parts.length) config.target = parts[++i];
                    else if (part == "--runner" && i + 1 < parts.length) config.runner = parts[++i];
                    else if (part == "--cmd" && i + 1 < parts.length) config.cmd = parts[++i];
                    else if (part == "--interp") config.interp = true;
                    else if (part == "--no-jit") config.noJit = true;
                    else if (part == "--jit") {} // compatibility: now automatic
                    else if (part == "--jit-stats") config.jitStats = true;
                    else if (part == "--profile") config.profile = true;
                    else if (part == "--profile-json" && i+1<parts.length) {
                        config.profileOutput=parts[++i]; config.profile=true;
                    }
                    else if (part == "--no-console") config.noConsole = true;
                    else if (part == "--standalone") config.standalone = true;
                    i++;
                }
            }
        } catch(e:Dynamic) { return null; }
        return config;
    }

    static function parseArgs(args:Array<String>):Config {
        var config = new Config();
        var i = 0;
        while (i < args.length) {
            var arg = args[i];
            if (arg == "--input" && i + 1 < args.length) config.input = args[++i];
            else if (arg == "--main" && i + 1 < args.length) config.main = args[++i];
            else if (arg == "--out" && i + 1 < args.length) config.out = args[++i];
            else if (arg == "--target" || arg == "--runner") {
                if (i + 1 >= args.length || args[i + 1].startsWith("--")) throw "Missing value for " + arg;
                if (arg == "--target") config.target = args[++i]; else config.runner = args[++i];
            }
            else if (arg == "--cmd" && i + 1 < args.length) config.cmd = args[++i];
            else if (arg == "--interp") config.interp = true;
            else if (arg == "--no-jit") config.noJit = true;
            else if (arg == "--jit") {} // compatibility: now automatic
            else if (arg == "--jit-stats") config.jitStats = true;
            else if (arg == "--profile") config.profile = true;
            else if (arg == "--profile-json") {
                if (i+1>=args.length || args[i+1]=="" || args[i+1].startsWith("--"))
                    throw "Missing path for --profile-json";
                config.profileOutput=args[++i]; config.profile=true;
            }
            else if (arg == "--no-console") config.noConsole = true;
            else if (arg == "--standalone") config.standalone = true;
            else if (!arg.startsWith("--")) {
                var cfg = parseConfigFile(arg);
                if (cfg != null) config = cfg;
                else if (config.input.length == 0) config.input = arg;
            }
            i++;
        }
        return config;
    }

    static function main() {
        var args = Sys.args();
        var vm = new VM();
        vm.jitEnabled = vm.jitEnabled && args.indexOf("--no-jit") < 0;
        vm.jitStats = vm.jitStats || args.indexOf("--jit-stats") >= 0;
        try {
            var profile=profileOptions(args);
            vm.profileEnabled=vm.profileEnabled || profile.enabled;
            if (profile.output!=null) vm.profileOutput=profile.output;
        } catch (e:Dynamic) {
            Sys.stderr().writeString("Error: "+Std.string(e)+"\n");
            Sys.exit(1); return;
        }
        vm.runFromSelf();
        if (args.length == 0) {
            showHelp();
            return;
        }

        var firstArg = args[0].toLowerCase();
        if (firstArg == "pkg" || firstArg == "epm") {
            if (!core.PackageCLI.run(args.slice(1))) Sys.exit(1);
            return;
        }
        if (core.PackageCLI.rejectLegacyCommand(firstArg)) {
            Sys.exit(1);
            return;
        }
        if (firstArg == "help") { showHelp(); return; }
        if (firstArg == "version") { showVersion(); return; }
        if (firstArg == "platform") {
            Sys.println("Platform: " + RuntimeTarget.host());
            Sys.println("Architecture: " + RuntimeTarget.hostArch());
            Sys.println("Target: " + RuntimeTarget.hostTarget());
            Sys.println("Native JIT: " + (core.jit.NativeJit.supported() ? "available" : "VM fallback"));
            return;
        }
        if (firstArg == "runtime-info") {
            if (args.length != 2) { Sys.println("Usage: epsilon runtime-info <file>"); Sys.exit(1); return; }
            try {
                Sys.println("Targets: "+RuntimeTarget.inspectPath(args[1]).join(", "));
            } catch (e:Dynamic) { Sys.println("Runtime error: "+Std.string(e)); Sys.exit(1); }
            return;
        }
        if (firstArg == "decompile") {
            if (!core.Decompiler.runCli(args.slice(1))) {
                Sys.exit(1);
            }
            return;
        }
        if (firstArg == "init") {
            PackageManager.init(args.length > 1 ? args[1] : "");
            return;
        }
        if (firstArg == "run") { runProject(args.slice(1)); return; }
        if (firstArg == "build") {
            if (profileOptions(args).enabled) {
                Sys.stderr().writeString("Profile the running program, not the build. Use epsilon run --profile.\n");
                Sys.exit(1); return;
            }
            buildProject(args.slice(1)); return;
        }
        if (firstArg == "check") {
            if (args.length < 2) Sys.println("Error: check requires file path");
            else checkFile(args[1], args.length >= 4 && args[2] == "--source" ? args[3] : null);
            return;
        }

        var config:Config;
        try { config = parseArgs(args); } catch (e:Dynamic) {
            Sys.stderr().writeString("Error: " + Std.string(e) + "\n");
            Sys.exit(1);
            return;
        }
        if (config.input == "" || config.main == "") {
            Sys.println("Error: Input file and Main class are required.");
            showHelp();
            return;
        }

        if (config.interp) {
            if (config.target != "" || config.runner != "") {
                Sys.stderr().writeString("--target and --runner apply to builds, not --interp.\n");
                Sys.exit(1);
                return;
            }
            var profile=profileOptions(args);
            runFile(config.input, config.main, config.cmd, config.noJit, config.jitStats,
                config.profile || profile.enabled, profile.output!=null ? profile.output : config.profileOutput);
        } else if (config.profile || profileOptions(args).enabled) {
            Sys.stderr().writeString("Runtime profiling requires --interp (or run an exported executable with --profile).\n");
            Sys.exit(1);
        } else if (!compileToExe(config.input, config.out, config.main, config.cmd, config.noConsole,
            config.standalone, config.target, config.runner)) Sys.exit(1);
    }
}
