package core.packages;

import haxe.Json;
import haxe.io.Path;
import sys.FileSystem;
import sys.io.File;

using StringTools;

typedef ManifestRecord = {
    var path:String;
    var state:String;
    var data:Dynamic;
    var detail:String;
}

/** Read-only queries for local and registry packages. No migration or cache creation. */
class PackageCatalog {
    public static function validName(name:String):Bool {
        return name != null && ~/^[A-Za-z_][A-Za-z0-9_]*$/.match(name);
    }

    static function isObject(value:Dynamic):Bool {
        return switch (Type.typeof(value)) {
            case TObject: true;
            default: false;
        };
    }

    public static function sortedFields(value:Dynamic):Array<String> {
        if (!isObject(value)) return [];
        var fields = Reflect.fields(value);
        fields.sort(Reflect.compare);
        return fields;
    }

    static function regular(path:String):Bool {
        return FileSystem.exists(path) && !FileSystem.isDirectory(path);
    }

    public static function inspect(directory:String, ?expectedName:String):ManifestRecord {
        var path = directory + "/build.json";
        var legacy = directory + "/epsilon.json";
        if (!FileSystem.exists(path) && FileSystem.exists(legacy)) path = legacy;
        if (!FileSystem.exists(directory))
            return {path:path, state:"MISSING", data:null, detail:"Package directory not found"};
        if (!regular(path))
            return {path:path, state:"INVALID", data:null, detail:"Manifest not found or is not a file"};
        try {
            var data:Dynamic = Json.parse(File.getContent(path));
            if (!isObject(data)) throw "Manifest must be a JSON object";
            var name:Dynamic = Reflect.field(data, "name");
            if (!Std.isOfType(name, String) || !validName(cast name)) throw "Invalid package name";
            if (expectedName != null && name != expectedName) throw "Manifest name does not match folder/dependency";
            var version:Dynamic = Reflect.field(data, "version");
            if (version != null && !Std.isOfType(version, String)) throw "Version must be a string";
            var deps:Dynamic = Reflect.field(data, "dependencies");
            if (deps != null && !isObject(deps)) throw "Dependencies must be an object";
            for (dep in sortedFields(deps)) {
                var source:Dynamic = Reflect.field(deps, dep);
                if (!validName(dep) || !Std.isOfType(source, String) || (cast source:String).trim().length == 0)
                    throw "Invalid dependency: " + dep;
            }
            return {path:path, state:"CACHED", data:data, detail:path == legacy ? "Legacy manifest" : ""};
        } catch (e:Dynamic) {
            return {path:path, state:"INVALID", data:null, detail:Std.string(e)};
        }
    }

    static function value(data:Dynamic, key:String, fallback:String = "-"):String {
        return PackageView.clean(data == null ? null : Reflect.field(data, key), fallback);
    }

    static function sourceLabel(source:Dynamic):String {
        if (!Std.isOfType(source, String)) return "invalid";
        var s:String = cast source;
        if (s == "global:") return "global";
        if (s.startsWith("registry:")) return "registry";
        if (s.split("?")[0].split("#")[0].toLowerCase().endsWith(".zip")) return "archive";
        if (s.startsWith("git+") || s.startsWith("https://") || s.startsWith("http://") || s.startsWith("git@") || s.startsWith("ssh://")) return "git";
        return "local";
    }

    public static function globalPackages(store:String):Bool {
        PackageView.title("INSTALLED LIBRARIES", store);
        var rows:Array<Array<String>> = [];
        if (FileSystem.exists(store) && !FileSystem.isDirectory(store))
            return PackageView.error("Package store is not a directory");
        if (FileSystem.exists(store)) {
            var names = FileSystem.readDirectory(store);
            names.sort(Reflect.compare);
            for (name in names) {
                var dir = store + "/" + name;
                if (!validName(name) || !FileSystem.isDirectory(dir)) continue;
                var m = inspect(dir, name);
                rows.push([name, value(m.data, "version"), m.state,
                    m.data == null ? m.detail : value(m.data, "description")]);
            }
        }
        PackageView.table(["PACKAGE", "VERSION", "STATUS", "DESCRIPTION"], rows);
        Sys.println("  " + rows.length + " package(s) in cache.");
        return true;
    }

    public static function projectPackages(root:String, store:String):Bool {
        var m = inspect(root);
        if (m.data == null) return PackageView.error(m.detail + " (" + m.path + ")");
        PackageView.title("PROJECT DEPENDENCIES", value(m.data, "name") + " @ " + value(m.data, "version"));
        var rows:Array<Array<String>> = [];
        var deps = Reflect.field(m.data, "dependencies");
        for (name in sortedFields(deps)) {
            var r = inspect(store + "/" + name, name);
            rows.push([name, value(r.data, "version"), r.state, sourceLabel(Reflect.field(deps, name))]);
        }
        PackageView.table(["PACKAGE", "VERSION", "STATUS", "SOURCE"], rows);
        Sys.println("  " + rows.length + " direct dependency entries.");
        return true;
    }

    public static function localInfo(store:String, name:String):Bool {
        if (!validName(name)) return PackageView.error("Invalid package name");
        var dir = store + "/" + name;
        var m = inspect(dir, name);
        if (m.data == null) return PackageView.error(m.detail + " (" + m.path + ")");
        PackageView.title(name + " @ " + value(m.data, "version"));
        for (key in ["description", "kind", "author", "license", "homepage", "repository"]) {
            var field = Reflect.field(m.data, key);
            if (Std.isOfType(field, String) && (cast field:String).trim().length > 0) PackageView.info(key, field);
        }
        var keywords = Reflect.field(m.data, "keywords");
        if (Std.isOfType(keywords, Array)) {
            var labels:Array<String> = [];
            for (word in (cast keywords:Array<Dynamic>))
                if (Std.isOfType(word, String)) labels.push(PackageView.clean(word));
            if (labels.length > 0) PackageView.info("keywords", labels.join(", "));
        }
        PackageView.info("status", "CACHED");
        PackageView.info("location", dir);
        PackageView.info("manifest", Path.withoutDirectory(m.path));
        var marker = dir + "/.epsilon-source";
        PackageView.info("source", regular(marker) ? sourceLabel(File.getContent(marker).trim()) : "untracked (global)");
        var folders:Array<String> = [];
        for (folder in ["src", "bin", "native-src", "examples", "assets", "docs"]) {
            var path = dir + "/" + folder;
            if (FileSystem.exists(path) && FileSystem.isDirectory(path)) folders.push(folder + "/");
        }
        PackageView.info("layout", folders.length == 0 ? "root/ (legacy)" : folders.join("  "));
        var deps = Reflect.field(m.data, "dependencies");
        var rows:Array<Array<String>> = [];
        for (dep in sortedFields(deps)) {
            var r = inspect(store + "/" + dep, dep);
            rows.push([dep, value(r.data, "version"), r.state, sourceLabel(Reflect.field(deps, dep))]);
        }
        if (rows.length > 0) {
            Sys.println("");
            PackageView.table(["DEPENDENCY", "VERSION", "STATUS", "SOURCE"], rows);
        } else PackageView.info("dependencies", "none");
        return true;
    }

    public static function search(packages:Dynamic, query:String):Bool {
        if (!isObject(packages)) return PackageView.error("Invalid registry: missing packages object");
        PackageView.title("REGISTRY SEARCH", query.length == 0 ? "All packages" : "Query: " + query);
        var rows:Array<Array<String>> = [];
        var q = query.toLowerCase();
        for (name in sortedFields(packages)) {
            var pkg = Reflect.field(packages, name);
            if (!validName(name) || !isObject(pkg)) continue;
            var desc = value(pkg, "description");
            var keywords = value(pkg, "keywords", "");
            if ((name + " " + desc + " " + keywords).toLowerCase().indexOf(q) >= 0)
                rows.push([name, value(pkg, "latest"), desc]);
        }
        PackageView.table(["PACKAGE", "LATEST", "DESCRIPTION"], rows);
        Sys.println("  " + rows.length + " result(s).");
        return true;
    }

    public static function registryInfo(packages:Dynamic, name:String):Bool {
        if (!validName(name)) return PackageView.error("Invalid package name");
        if (!isObject(packages)) return PackageView.error("Invalid registry");
        var pkg = Reflect.field(packages, name);
        if (!isObject(pkg)) return PackageView.error("Package not found: " + name);
        PackageView.title(name + " @ " + value(pkg, "latest"));
        for (key in ["description", "author", "license", "homepage", "repository"]) {
            if (Std.isOfType(Reflect.field(pkg, key), String)) PackageView.info(key, Reflect.field(pkg, key));
        }
        var versions = sortedFields(Reflect.field(pkg, "versions"));
        PackageView.info("versions", versions.length == 0 ? "-" : versions.join(", "));
        return true;
    }

    public static function doctor(root:String, store:String):Bool {
        PackageView.title("DEPENDENCY CHECK", root);
        var m = inspect(root);
        if (m.data == null) return PackageView.error(m.detail + " (" + m.path + ")");
        var visited:Map<String,Bool> = new Map();
        var problems = 0;
        function visit(deps:Dynamic):Void {
            for (name in sortedFields(deps)) {
                if (visited.exists(name)) continue;
                visited.set(name, true);
                var r = inspect(store + "/" + name, name);
                if (r.data == null) {
                    PackageView.message(r.state, name + ": " + r.detail);
                    problems++;
                } else {
                    PackageView.message("OK", name + " @ " + value(r.data, "version"));
                    visit(Reflect.field(r.data, "dependencies"));
                }
            }
        }
        visit(Reflect.field(m.data, "dependencies"));
        Sys.println("  " + [for (name in visited.keys()) name].length + " package(s) checked; " + problems + " problem(s).");
        Sys.println("  Manifest/cache check only; no native binary or source verification.");
        return problems == 0;
    }
}
