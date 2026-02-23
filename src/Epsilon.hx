package;

import core.VM;
import core.Builder;
import compiler.Lexer;
import compiler.Parser;
import compiler.Compiler;
import compiler.TypeChecker;

using StringTools;

class Config {
    public var input:String = "";
    public var main:String = "";
    public var out:String = "a.exe";
    public var cmd:String = "";
    public var interp:Bool = false;

    public function new() {}
}

class Epsilon {
    static inline var VERSION = "0.1.0";

    static function showHelp() {
        Sys.println("=== Epsilon Language ===");
        Sys.println("");
        Sys.println("Options:");
        Sys.println("  --input <file>                         - input file (.epsilon)");
        Sys.println("  --main <class>                         - main class (e.g., Ts, Main)");
        Sys.println("  --out <file>                           - output file (default: a.exe)");
        Sys.println("  --cmd <command>                        - command to execute after compilation");
        Sys.println("  --interp                               - run on VM instead of compiling");
        Sys.println("");
        Sys.println("Commands:");
        Sys.println("  help                                   - show this message");
        Sys.println("  version                                - show version");
        Sys.println("  check <file>                           - type check a file without compiling");
        Sys.println("");
    }

    static function showVersion() {
        Sys.println('Epsilon $VERSION');
    }

    static function parseConfigFile(filePath:String):Config {
        var config = new Config();

        if (!sys.FileSystem.exists(filePath)) {
            Sys.println('Error: config file not found: $filePath');
        }

        try {
            var content = sys.io.File.getContent(filePath);
            var lines = content.split("\n");

            for (line in lines) {
                line = line.trim();
                if (line.length == 0 || line.charAt(0) == "#") {
                    continue;
                }

                var parts = line.split(" ");
                var i = 0;
                while (i < parts.length) {
                    var part = parts[i].trim();
                    if (part.length == 0) {
                        i++;
                        continue;
                    }

                    if (part == "--input" && i + 1 < parts.length) {
                        config.input = parts[++i];
                    } else if (part == "--main" && i + 1 < parts.length) {
                        config.main = parts[++i];
                    } else if (part == "--out" && i + 1 < parts.length) {
                        config.out = parts[++i];
                    } else if (part == "--cmd" && i + 1 < parts.length) {
                        config.cmd = parts[++i];
                    } else if (part == "--interp") {
                        config.interp = true;
                    }
                    i++;
                }
            }
        } catch(e:Dynamic) {
            Sys.println("Error reading config: " + e);
            return null;
        }

        return config;
    }

    static function parseArgs(args:Array<String>):Config {
        var config = new Config();
        var i = 0;

        while (i < args.length) {
            var arg = args[i];

            if (arg == "--input" && i + 1 < args.length) {
                config.input = args[++i];
            } else if (arg == "--main" && i + 1 < args.length) {
                config.main = args[++i];
            } else if (arg == "--out" && i + 1 < args.length) {
                config.out = args[++i];
            } else if (arg == "--cmd" && i + 1 < args.length) {
                config.cmd = args[++i];
            } else if (arg == "--interp") {
                config.interp = true;
            } else if (!arg.startsWith("--")) {
                var cfg = parseConfigFile(arg);
                if (cfg != null) {
                    config = cfg;
                } else if (config.input.length == 0) {
                    config.input = arg;
                }
            }
            i++;
        }

        return config;
    }

    static function mergeConfigs(fileConfig:Config, argConfig:Config):Config {
        var result = new Config();

        result.input = argConfig.input.length > 0 ? argConfig.input : fileConfig.input;
        result.main = argConfig.main.length > 0 ? argConfig.main : fileConfig.main;
        result.out = argConfig.out != "a.exe" ? argConfig.out : fileConfig.out;
        result.cmd = argConfig.cmd.length > 0 ? argConfig.cmd : fileConfig.cmd;
        result.interp = argConfig.interp || fileConfig.interp;

        return result;
    }

    static function compileToExe(filePath:String, outputPath:String, ?mainClass:String, ?cmd:String):Bool {
        Sys.println('Compiling: $filePath');

        if (!sys.FileSystem.exists(filePath)) {
            Sys.println('Error: file not found: $filePath');
            return false;
        }

        var source:String = "";
        try {
            var bytes = sys.io.File.getBytes(filePath);
            source = bytes.toString();
        } catch(e:Dynamic) {
            Sys.println("Error reading file: " + e);
            return false;
        }

        var lexer = new Lexer(source);
        var tokens = lexer.scan();

        var parser = new Parser(tokens, source, filePath);
        var ast = parser.parse();

        var compiler = new Compiler();
        var bc = compiler.compile(ast, mainClass);

        var runnerPath = "bin/cpp/Epsilon.exe";
        if (sys.FileSystem.exists(runnerPath)) {
            Builder.bundle(runnerPath, bc, outputPath);
            Sys.println('Successfully compiled to: $outputPath');

            if (cmd != null && cmd.length > 0) {
                var exitCode = Sys.command(cmd);
                if (exitCode != 0) {
                    Sys.println('Command failed with exit code: $exitCode');
                    return false;
                }
            }

            return true;
        } else {
            Sys.println('Error: runner not found: $runnerPath');
            return false;
        }
    }

    static function checkFile(filePath:String):Bool {
        if (!sys.FileSystem.exists(filePath)) {
            Sys.println('Error: file not found: $filePath');
            return false;
        }

        var source:String = "";
        try {
            var bytes = sys.io.File.getBytes(filePath);
            source = bytes.toString();
        } catch(e:Dynamic) {
            Sys.println("Error reading file: " + e);
            return false;
        }

        var lexer = new Lexer(source);
        var tokens = lexer.scan();

        var parser = new Parser(tokens, source, filePath);
        var ast = parser.parse();

        var typeChecker = new TypeChecker();
        typeChecker.check(ast);

        Sys.println('Type checking passed: $filePath');
        return true;
    }

    static function runFile(filePath:String, ?mainClass:String, ?cmd:String) {
        if (!sys.FileSystem.exists(filePath)) {
            Sys.println('Error: file not found: $filePath');
            return;
        }

        var source:String = "";
        try {
            var bytes = sys.io.File.getBytes(filePath);
            source = bytes.toString();
        } catch(e:Dynamic) {
            Sys.println("Error reading file: " + e);
            return;
        }

        var lexer = new Lexer(source);
        var tokens = lexer.scan();

        var parser = new Parser(tokens, source, filePath);
        var ast = parser.parse();

        var compiler = new Compiler();
        var bc = compiler.compile(ast, mainClass);

        var vm = new VM();
        vm.run(bc);

        if (cmd != null && cmd.length > 0) {
            var exitCode = Sys.command(cmd);
            if (exitCode != 0) {
                Sys.println('Command failed with exit code: $exitCode');
            }
        }
    }

    static function main() {
        var vm = new VM();
        vm.runFromSelf();

        var args = Sys.args();

        if (args.length == 0) {
            showHelp();
            return;
        }

        var firstArg = args[0].toLowerCase();
        if (firstArg == "help") {
            showHelp();
            return;
        }
        if (firstArg == "version") {
            showVersion();
            return;
        }
        if (firstArg == "check") {
            if (args.length < 2) {
                Sys.println("Error: check requires file path");
                return;
            }
            checkFile(args[1]);
            return;
        }

        var config = parseArgs(args);

        if (config.input == null || config.input.length == 0) {
            Sys.println("Error: no input file specified (use --input <file> or pass file as first arg)");
            showHelp();
            return;
        }

        if (config.main == null || config.main.length == 0) {
            Sys.println("Error: no main class specified (use --main ClassName)");
            showHelp();
            return;
        }

        if (config.interp) {
            runFile(config.input, config.main, config.cmd);
        } else {
            compileToExe(config.input, config.out, config.main, config.cmd);
        }
    }
}
