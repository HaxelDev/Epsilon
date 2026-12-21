package core;

import core.packages.PackageView;
using StringTools;

/** Namespaced Epsilon package manager. Both pkg and epm use this dispatcher. */
class PackageCLI {
    public static function help():Bool {
        PackageView.title("EPSILON PACKAGE MANAGER");
        Sys.println("  Usage: epsilon pkg <command> [arguments]");
        Sys.println("  Alias: epsilon epm <command> [arguments]");
        Sys.println("");
        var commands = [
            ["init [name]", "Create a library in the current directory"],
            ["add <name> [source]", "Add cached library or install from source"],
            ["install [spec ...]", "Install dependencies or package(s)"],
            ["remove <name>", "Remove project dependency (keep shared cache)"],
            ["list [--global]", "List project dependencies or global packages"],
            ["info <name> [--registry]", "Inspect cached or registry package"],
            ["search [query]", "Search the configured HTTPS registry"],
            ["path [name]", "Print package path (no formatting)"],
            ["doctor", "Check local dependency manifests recursively"],
            ["format", "Format the current manifest (keep all fields)"],
            ["publish [package-dir] [--dry-run]", "Upload a release to your registry"],
            ["help", "Show this menu"]
        ];
        for (row in commands) Sys.println("  " + StringTools.rpad(row[0], " ", 39) + " " + row[1]);
        Sys.println("");
        return true;
    }

    /** Reject former top-level package commands with a migration hint.
        Do not pass these names to the compiler's config-file parser. */
    public static function rejectLegacyCommand(command:String):Bool {
        switch (command) {
            case "add", "remove", "install", "list", "info", "search", "path", "doctor", "format", "publish":
                Sys.stderr().writeString("Error: Package commands now use pkg or epm. Run epsilon pkg " + command + " [arguments].\n");
                return true;
            default:
                return false;
        }
    }

    /** Publish via the locally installed, trusted registry client.
        Credentials are read by that process; they are never CLI arguments. */
    static function publish(args:Array<String>):Bool {
        var dryRun = false;
        var source = Sys.getCwd();
        var hasSource = false;
        for (arg in args) {
            if (arg == "--dry-run") dryRun = true;
            else if (arg.startsWith("--") || hasSource)
                return PackageView.error("Usage: epsilon pkg publish [package-dir] [--dry-run]");
            else {
                source = sys.FileSystem.fullPath(arg);
                hasSource = true;
            }
        }
        var publisher = Sys.getEnv("EPSILON_PUBLISHER");
        if (publisher == null || publisher.length == 0)
            return PackageView.error("Set EPSILON_PUBLISHER to the full path of publisher.py");
        var script = sys.FileSystem.fullPath(publisher);
        if (!sys.FileSystem.exists(script) || sys.FileSystem.isDirectory(script))
            return PackageView.error("Registry publisher not found: " + script);
        var python = Sys.getEnv("EPSILON_PYTHON");
        if (python == null || python.length == 0) python = Sys.systemName() == "Windows" ? "python" : "python3";
        var command = [script, source];
        if (dryRun) command.push("--dry-run");
        return Sys.command(python, command) == 0;
    }

    public static function run(args:Array<String>):Bool {
        try {
            if (args.length == 0) return help();
            var cmd = args[0].toLowerCase();
            var rest = args.slice(1);
            switch (cmd) {
                case "help", "--help", "-h":
                    if (rest.length == 0) return help();
                case "init":
                    if (rest.length <= 1) return PackageManager.initLibrary(rest.length == 1 ? rest[0] : "");
                case "add":
                    if (rest.length >= 1 && rest.length <= 2)
                        return PackageManager.add(rest[0], rest.length == 2 ? rest[1] : null);
                case "install":
                    if (rest.length == 0) return PackageManager.install();
                    for (spec in rest) if (!PackageManager.installNamed(spec)) return false;
                    return true;
                case "remove":
                    if (rest.length == 1) return PackageManager.remove(rest[0]);
                case "list":
                    if (rest.length == 0) return PackageManager.list();
                    if (rest.length == 1 && rest[0] == "--global") return PackageManager.listGlobal();
                case "info":
                    if (rest.length == 1) return PackageManager.info(rest[0]);
                    if (rest.length == 2 && rest[1] == "--registry") return PackageManager.infoRegistry(rest[0]);
                case "search":
                    return PackageManager.search(rest.join(" "));
                case "path":
                    if (rest.length <= 1) return PackageManager.path(rest.length == 1 ? rest[0] : null);
                case "doctor":
                    if (rest.length == 0) return PackageManager.doctor();
                case "publish":
                    return publish(rest);
                case "format":
                    if (rest.length == 0) return PackageManager.formatManifest();
                default: return PackageView.error("Unknown package command: " + cmd);
            }
            return PackageView.error("Unknown command or invalid arguments. Run epsilon pkg help.");
        } catch (e:Dynamic) {
            return PackageView.error(e);
        }
    }
}
