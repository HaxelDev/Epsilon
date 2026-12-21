package core.decompile;

import haxe.io.Path;
import sys.FileSystem;
import sys.io.File;
using StringTools;

typedef ModuleOrigin = {
    var kind:String; // local, package, std
    var module:String; // dotted module name, never a raw filesystem path
    var pkg:String;
}

typedef ProjectPlan = {
    var files:Map<String,String>;
    var entry:String;
    var main:String;
    var modules:Int;
    var classes:Int;
    var packages:Array<String>;
    var unclassified:Array<String>;
}

/** Rebuild a project from source-path evidence and recovered class bodies.
    Raw debug paths are only used as data, never as output paths. */
class ProjectRecovery {
    var a:ProgramAnalysis;
    var source:SourceRecovery;
    var paths:Map<String,Array<String>> = new Map();
    var roots:Array<String> = [];
    var origins:Map<String,ModuleOrigin> = new Map();
    var unclassified:Array<String> = [];
    var moduleClasses:Map<String,Array<String>> = new Map();
    var moduleNames:Map<String,String> = new Map();

    public function new(a:ProgramAnalysis, locations:Bool = false) {
        this.a = a;
        source = new SourceRecovery(a,locations,true);
        for (ds in a.debugAt) for (d in ds) {
            var fn:Dynamic = Expressions.get(d,"functionName");
            var file:Dynamic = Expressions.get(d,"file");
            if (!Std.isOfType(fn,String) || !Std.isOfType(file,String)) continue;
            var owner = (cast fn:String).split(".")[0];
            if (Expressions.get(a.reflection,owner) == null) continue;
            var path = normalize(cast file);
            if (!path.endsWith(".eps")) continue;
            if (!paths.exists(owner)) paths.set(owner,[]);
            if (paths.get(owner).indexOf(path) < 0) paths.get(owner).push(path);
        }
    }

    static function normalize(s:String):String {
        s = s.replace("\\","/");
        while (s.startsWith("./")) s = s.substr(2);
        while (s.endsWith("/") && s.length > 1 && !~/^[A-Za-z]:\/$/.match(s)) s = s.substr(0,s.length-1);
        return s;
    }
    static function absolute(s:String):Bool return s.startsWith("/") || ~/^[A-Za-z]:\//.match(s);
    static function safePart(s:String):Bool {
        return Expressions.ident(s) && !~/^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$/i.match(s);
    }
    static function moduleName(rel:String):String {
        if (!rel.endsWith(".eps")) throw "Project recovery: invalid module suffix";
        var parts = rel.substr(0,rel.length-4).split("/");
        for (p in parts) if (!safePart(p)) throw "Project recovery: unsafe or unsupported module path " + rel;
        // Epsilon handles std.* specially; never generate a shadow std module.
        if (parts[0] == "std") throw "Project recovery: local std module is ambiguous";
        return parts.join(".");
    }

    static function external(path:String):Null<ModuleOrigin> {
        var p = ~/(^|\/)packages\/([A-Za-z_][A-Za-z0-9_]*)\/(?:src\/)?((?:[A-Za-z_][A-Za-z0-9_]*\/)*[A-Za-z_][A-Za-z0-9_]*)\.eps$/;
        if (p.match(path)) {
            var pkg = p.matched(2);
            if (!safePart(pkg)) throw "Project recovery: unsafe package name " + pkg;
            var m = moduleName(p.matched(3) + ".eps");
            return {kind:"package",module:pkg + "." + m,pkg:pkg};
        }
        var std = ~/(^|\/)std\/([A-Za-z_][A-Za-z0-9_]*)\.eps$/;
        if (std.match(path)) return {kind:"std",module:std.matched(2),pkg:""};
        return null;
    }

    static function rootOf(path:String):String {
        var at = path.lastIndexOf("/src/");
        if (at >= 0) return path.substr(0,at+4);
        if (path.startsWith("src/")) return "src";
        var slash = path.lastIndexOf("/");
        if (slash < 0) return "";
        return slash == 0 ? "/" : path.substr(0,slash);
    }

    static function relative(path:String,root:String):Null<String> {
        if (root == "") return absolute(path) ? null : path;
        var prefix = root.endsWith("/") ? root : root + "/";
        var drive = ~/^[A-Za-z]:\//.match(root);
        return (drive ? path.toLowerCase().startsWith(prefix.toLowerCase()) : path.startsWith(prefix)) ?
            path.substr(prefix.length) : null;
    }

    function addRoot(r:String):Void {
        if (roots.indexOf(r) < 0) roots.push(r);
    }

    function initRoots(main:String,overrideRoot:Null<String>):Void {
        var candidates = paths.get(main);
        if (candidates == null || candidates.length == 0)
            throw "Project recovery: main class has no source path (debug metadata required)";
        // Prefer the relative entry path; imported files are often absolute.
        var entryPaths = candidates.copy();
        entryPaths.sort(function(x,y) {
            if (absolute(x) != absolute(y)) return absolute(x) ? 1 : -1;
            return Reflect.compare(x,y);
        });
        var entry = entryPaths[0];
        if (external(entry) != null) throw "Project recovery: entry class originates in a library";
        var base = rootOf(entry);
        if (overrideRoot != null) {
            var manual = normalize(overrideRoot);
            if (!absolute(manual) || manual.indexOf("..") >= 0)
                throw "Project recovery: --source-root must be an absolute original source directory";
            addRoot(manual);
            if (!absolute(base)) addRoot(base);
            else if (relative(entry,manual) == null) throw "Project recovery: --source-root does not contain entry";
        } else {
            addRoot(base);
            if (!absolute(base) && base != "") {
                var possible = new Map<String,Bool>();
                for (files in paths) for (file in files) {
                    if (!absolute(file) || external(file) != null) continue;
                    var marker = "/" + base + "/";
                    var pos = file.lastIndexOf(marker);
                    if (pos >= 0) {
                        var root = file.substr(0,pos+marker.length-1);
                        possible.set(root,true);
                    }
                }
                var matched = [for (r in possible.keys()) r];
                if (matched.length > 1) throw "Project recovery: ambiguous source roots; use --source-root";
                if (matched.length == 1) addRoot(matched[0]);
            } else if (absolute(base) && base.endsWith("/src")) addRoot("src");
        }
    }

    function classify(path:String):Null<ModuleOrigin> {
        // Library-cache and standard paths have priority over a broad project root.
        var ext = external(path);
        if (ext != null) return ext;
        for (root in roots) if (root != "") {
            var rel = relative(path,root);
            if (rel != null) return {kind:"local",module:moduleName(rel),pkg:""};
        }
        if (roots.indexOf("") >= 0 && !absolute(path))
            return {kind:"local",module:moduleName(path),pkg:""};
        return null;
    }

    function index(main:String,overrideRoot:Null<String>):Void {
        roots = []; origins = new Map(); unclassified = [];
        moduleClasses = new Map(); moduleNames = new Map();
        initRoots(main,overrideRoot);
        if (a.reflection == null) throw "Project recovery: missing reflection metadata";
        var all = Reflect.fields(a.reflection);
        all.sort(Reflect.compare);
        for (name in all) {
            var files = paths.get(name);
            if (files == null) { unclassified.push(name); continue; }
            var found:Null<ModuleOrigin> = null;
            var missing = false;
            for (file in files) {
                var o = classify(file);
                if (o == null) { missing = true; continue; }
                if (found != null && (found.kind != o.kind || found.module != o.module))
                    throw "Project recovery: conflicting source paths for " + name;
                found = o;
            }
            if (found == null) { unclassified.push(name); continue; }
            if (missing) throw "Project recovery: partly unresolved source paths for " + name;
            origins.set(name,found);
            if (found.kind == "local") {
                if (!moduleClasses.exists(found.module)) {
                    var lowered = found.module.toLowerCase();
                    if (moduleNames.exists(lowered) && moduleNames.get(lowered) != found.module)
                        throw "Project recovery: case-insensitive module collision " + found.module;
                    moduleNames.set(lowered,found.module);
                    moduleClasses.set(found.module,[]);
                }
                moduleClasses.get(found.module).push(name);
            }
        }
        var o = origins.get(main);
        if (o == null || o.kind != "local") throw "Project recovery: entry module could not be identified";
    }

    static function sorted<V>(m:Map<String,V>):Array<String> {
        var names = [for (s in m.keys()) s];
        names.sort(Reflect.compare);
        return names;
    }

    public function plan(?overrideRoot:String):ProjectPlan {
        var main = source.choose();
        if (!safePart(main)) throw "Project recovery: unsafe entry class name";
        index(main,overrideRoot);
        var mainModule = origins.get(main).module;
        var files:Map<String,String> = new Map();
        var deps:Map<String,String> = new Map();
        var count = 0;
        var reportModules:Dynamic = {};
        var modules = sorted(moduleClasses);
        for (m in modules) {
            var classes = moduleClasses.get(m);
            var bodies:Array<String> = [];
            var imports:Map<String,Bool> = new Map();
            for (c in classes) {
                var result = source.recoverClass(c);
                bodies.push(result.body); count++;
                for (n in result.dependencies) {
                    var origin = origins.get(n);
                    if (origin == null) throw "Project recovery: unresolved dependency " + c + " -> " + n + "; missing source metadata";
                    if (origin.kind == "std") continue;
                    if (origin.kind == "package") {
                        // Local modules shadow package imports in Epsilon.
                        if (moduleNames.exists(origin.module.toLowerCase()))
                            throw "Project recovery: package/local module collision " + origin.module;
                        deps.set(origin.pkg,"global:");
                        imports.set(origin.module,true);
                    } else if (origin.module != m) imports.set(origin.module,true);
                }
            }
            // Include even unused recoverable local modules in the entry module.
            // Import resolver already tracks visited source files (cycles are OK).
            if (m == mainModule) for (other in modules) if (other != m) imports.set(other,true);
            var list = sorted(imports);
            var text = SourceRecovery.header();
            for (imp in list) text += "import " + imp + ";\n";
            if (list.length > 0) text += "\n";
            text += bodies.join("\n");
            files.set("src/" + m.replace(".","/") + ".eps",text);
            Reflect.setField(reportModules,m,{classes:classes,imports:list});
        }
        var packageNames = sorted(deps);
        var manifestDeps:Dynamic = {};
        for (pkg in packageNames) Reflect.setField(manifestDeps,pkg,"global:");
        var entry = "src/" + mainModule.replace(".","/") + ".eps";
        var manifest = {name:"recovered_" + main.toLowerCase(),version:"0.1.0",main:main,entry:entry,
            out:"build/" + main + ".exe",standalone:true,noConsole:false,dependencies:manifestDeps};
        files.set("build.json",haxe.Json.stringify(manifest,null,"  ") + "\n");
        files.set("recovery.json",haxe.Json.stringify({format:"epsilon-project-recovery",version:"0.5.0",
            entry:entry,main:main,modules:reportModules,packages:packageNames,unclassified:unclassified,
            verified:false,notes:["Source candidate; original project settings/assets are not in bytecode.",
                "Unclassified classes are not copied; some may be standard/extern-only or missing debug metadata.",
                "Install matching global packages; verify with epsilon check and epsilon build."]},null,"  ") + "\n");
        return {files:files,entry:entry,main:main,modules:modules.length,classes:count,packages:packageNames,unclassified:unclassified.copy()};
    }

    // Render and validate before touching output. Stage in a new sibling dir;
    // never write a user-controlled debug path or replace an existing project.
    public static function save(plan:ProjectPlan,destination:String):Void {
        var dest = normalize(Path.normalize(destination));
        if (dest == "" || dest == "." || dest == ".." || FileSystem.exists(dest))
            throw "Refusing to overwrite existing project: " + dest;
        var parent = Path.directory(dest);
        if (parent != "" && (!FileSystem.exists(parent) || !FileSystem.isDirectory(parent)))
            throw "Project output parent directory must exist: " + parent;
        var stage = dest + ".recover-" + Std.string(Std.random(0x3fffffff));
        if (FileSystem.exists(stage)) throw "Project staging path already exists";
        FileSystem.createDirectory(stage);
        var written:Array<String> = [];
        var made:Array<String> = [];
        try {
            for (name in sorted(plan.files)) {
                var dir = stage;
                var parts = name.split("/");
                for (j in 0...(parts.length-1)) {
                    dir += "/" + parts[j];
                    if (!FileSystem.exists(dir)) { FileSystem.createDirectory(dir); made.push(dir); }
                }
                var file = stage + "/" + name;
                if (FileSystem.exists(file)) throw "Project output collision: " + name;
                written.push(file);
                File.saveContent(file,plan.files.get(name));
            }
            if (FileSystem.exists(dest)) throw "Refusing to overwrite existing project: " + dest;
            FileSystem.rename(stage,dest);
        } catch (e:Dynamic) {
            for (file in written) {
                try { if (FileSystem.exists(file)) FileSystem.deleteFile(file); } catch (_:Dynamic) {}
            }
            made.reverse();
            for (dir in made) {
                try { FileSystem.deleteDirectory(dir); } catch (_:Dynamic) {}
            }
            try { FileSystem.deleteDirectory(stage); } catch (_:Dynamic) {}
            throw e;
        }
    }
}
