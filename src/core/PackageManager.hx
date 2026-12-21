package core;

import haxe.Json;
import sys.io.File;
import core.packages.PackageCatalog;
import core.packages.PackageView;
import core.packages.PackageConsole;
import core.packages.PackageDownload;
import core.packages.PackageUrlPolicy;
import core.packages.PackageProgress;
import core.packages.LibraryTemplate;
import core.packages.ManifestFormat;

using StringTools;

class PackageManager {
    static inline var manifestName = "build.json";
    static inline var legacyManifestName = "epsilon.json";
    static inline var packageDirectory = "packages";

    static function normalize(path:String):String {
        return path.replace("\\", "/");
    }

    static function projectRoot():String {
        return normalize(Sys.getCwd());
    }

    static function validPackageName(name:String):Bool {
        return name != null && ~/^[A-Za-z_][A-Za-z0-9_]*$/.match(name);
    }

    static function manifestPath(directory:String):String {
        return normalize(directory + "/" + manifestName);
    }

    static function legacyManifestPath(directory:String):String {
        return normalize(directory + "/" + legacyManifestName);
    }

    static function packageHome():String {
        var overridePath = Sys.getEnv("EPSILON_HOME");
        if (overridePath != null && overridePath.length > 0) return normalize(sys.FileSystem.absolutePath(overridePath));
        if (Sys.systemName() != "Windows") {
            var home = Sys.getEnv("HOME");
            if (Sys.systemName() == "Linux") {
                var xdg = Sys.getEnv("XDG_DATA_HOME");
                if (xdg != null && StringTools.startsWith(xdg, "/")) return normalize(xdg + "/epsilon");
                if (home != null && home.length > 0) return normalize(home + "/.local/share/epsilon");
            } else if (Sys.systemName() == "Mac" && home != null && home.length > 0)
                return normalize(home + "/Library/Application Support/Epsilon");
            throw "Cannot determine package home. Set EPSILON_HOME.";
        }
        var localAppData = Sys.getEnv("LOCALAPPDATA");
        if (localAppData != null && localAppData.length > 0) {
            return normalize(localAppData + "/Epsilon");
        }
        var userProfile = Sys.getEnv("USERPROFILE");
        if (userProfile != null && userProfile.length > 0) {
            return normalize(userProfile + "/AppData/Local/Epsilon");
        }
        return "C:/Epsilon";
    }

    static function packageStore():String {
        return normalize(packageHome() + "/" + packageDirectory);
    }

    static function readManifest(directory:String):Dynamic {
        var path = manifestPath(directory);
        if (!sys.FileSystem.exists(path)) {
            var legacyPath = legacyManifestPath(directory);
            if (!sys.FileSystem.exists(legacyPath)) return null;
            try {
                var legacyManifest = Json.parse(File.getContent(legacyPath));
                File.saveContent(path, Json.stringify(legacyManifest, null, "  ") + "\n");
                sys.FileSystem.deleteFile(legacyPath);
                PackageView.message("OK", 'Migrated ${legacyManifestName} to ${manifestName}.');
                return legacyManifest;
            } catch (error:Dynamic) {
                PackageView.error('could not migrate ${legacyPath}: ${Std.string(error)}');
                return null;
            }
        }
        try {
            return Json.parse(File.getContent(path));
        } catch (error:Dynamic) {
            PackageView.error('invalid manifest ${path}: ${Std.string(error)}');
            return null;
        }
    }

    static function writeManifest(directory:String, manifest:Dynamic):Bool {
        try {
            File.saveContent(manifestPath(directory), ManifestFormat.render(manifest));
            return true;
        } catch (error:Dynamic) {
            PackageView.error('could not write manifest: ${Std.string(error)}');
            return false;
        }
    }

    static function ensurePackageDirectory():Void {
        var home = packageHome();
        var packagesPath = packageStore();
        if (!sys.FileSystem.exists(home)) sys.FileSystem.createDirectory(home);
        if (!sys.FileSystem.exists(packagesPath)) sys.FileSystem.createDirectory(packagesPath);
    }

    static function removeDirectory(path:String):Void {
        if (!sys.FileSystem.exists(path)) return;
        for (entry in sys.FileSystem.readDirectory(path)) {
            var child = normalize(path + "/" + entry);
            if (sys.FileSystem.isDirectory(child)) removeDirectory(child);
            else sys.FileSystem.deleteFile(child);
        }
        sys.FileSystem.deleteDirectory(path);
    }

    static function copyDirectory(source:String, destination:String):Bool {
        PackageView.message("COPY", "Copying package files");
        var progress = new PackageProgress("Copy");
        try {
            copyTree(source, destination, progress);
            progress.setTotal(progress.received);
            progress.finish();
            return true;
        } catch (error:Dynamic) {
            progress.fail();
            return PackageView.error("Could not copy package: " + Std.string(error));
        }
    }

    static function copyTree(source:String, destination:String, progress:PackageProgress):Void {
        sys.FileSystem.createDirectory(destination);
        for (entry in sys.FileSystem.readDirectory(source)) {
            if (entry == ".git" || entry == ".epsilon" || entry == ".epsilon-source") continue;
            var sourcePath = normalize(source + "/" + entry);
            var destinationPath = normalize(destination + "/" + entry);
            if (sys.FileSystem.isDirectory(sourcePath)) {
                copyTree(sourcePath, destinationPath, progress);
            } else {
                File.copy(sourcePath, destinationPath);
                var size = sys.FileSystem.stat(destinationPath).size;
                if (size >= 0) progress.advance(size);
            }
        }
    }

    static function registry():Dynamic {
        var url = Sys.getEnv("EPSILON_REGISTRY");
        if (!PackageUrlPolicy.registryAllowed(url))
            throw "Set EPSILON_REGISTRY to an HTTPS registry.json URL, or http://127.0.0.1:<port>/registry.json for local development";
        PackageView.message("REGISTRY", "Loading package index...");
        var content:String = null;
        if (PackageUrlPolicy.localOrigin(url) != null) {
            var tmp = tempDirectory();
            try {
                var file = tmp + "/registry.json";
                PackageDownload.fetch(url, file, 8388608, false);
                content = File.getContent(file);
            } catch (e:Dynamic) {
                removeDirectory(tmp);
                throw e;
            }
            removeDirectory(tmp);
        } else {
            // Preserve the existing HTTPS registry transport and TLS verification.
            content = haxe.Http.requestUrl(url);
        }
        var result = Json.parse(content);
        PackageView.message("OK", "Package index loaded");
        return result;
    }

    static function registrySource(spec:String):String {
        try {
            var parts = spec.replace("==", "@").split("@");
            if (parts.length > 2 || !validPackageName(parts[0])) throw "Invalid package name";
            var name = parts[0];
            var pkg = Reflect.field(Reflect.field(registry(), "packages"), name);
            if (pkg == null) throw 'Package not found: $name';
            var version:String = parts.length == 2 ? parts[1] : Reflect.field(pkg, "latest");
            var release = Reflect.field(Reflect.field(pkg, "versions"), version);
            if (release == null) throw 'Version not found: $version';
            var url:String = Reflect.field(release, "source");
            var ref:String = Reflect.field(release, "ref");
            var refPattern = ~/^[A-Za-z0-9][A-Za-z0-9._\/-]*$/;
            if (url != null && isZipSource(url) && PackageUrlPolicy.archiveAllowed(url, Sys.getEnv("EPSILON_REGISTRY"))) return url;
            if (url == null || !url.startsWith("https://") || url.indexOf("#") >= 0 || ref == null || !refPattern.match(ref))
                throw "Invalid registry release";
            return "git+" + url + "#" + ref;
        } catch (e:Dynamic) {
            throw e;
        }
    }

    public static function search(query:String):Bool {
        try { return PackageCatalog.search(Reflect.field(registry(), "packages"), query); }
        catch (e:Dynamic) { return PackageView.error(e); }
    }

    public static function info(name:String):Bool {
        try {
            if (!validPackageName(name)) return PackageView.error("Invalid package name");
            if (sys.FileSystem.exists(packageStore() + "/" + name)) return PackageCatalog.localInfo(packageStore(), name);
            return infoRegistry(name);
        } catch (e:Dynamic) { return PackageView.error(e); }
    }

    public static function infoRegistry(name:String):Bool {
        try { return PackageCatalog.registryInfo(Reflect.field(registry(), "packages"), name); }
        catch (e:Dynamic) { return PackageView.error(e); }
    }

    public static function initLibrary(name:String):Bool {
        try { return LibraryTemplate.create(projectRoot(), name); }
        catch (e:Dynamic) { return PackageView.error(e); }
    }

    public static function doctor():Bool {
        try { return PackageCatalog.doctor(projectRoot(), packageStore()); }
        catch (e:Dynamic) { return PackageView.error(e); }
    }

    public static function formatManifest():Bool {
        try {
            var m = PackageCatalog.inspect(projectRoot());
            if (m.data == null) return PackageView.error(m.detail + " (" + m.path + ")");
            var text = ManifestFormat.render(m.data);
            if (File.getContent(m.path) == text) PackageView.message("OK", "Manifest is already formatted.");
            else {
                File.saveContent(m.path, text);
                PackageView.message("FORMATTED", m.path);
            }
            return true;
        } catch (e:Dynamic) { return PackageView.error(e); }
    }

    static function isGitSource(source:String):Bool {
        return source.startsWith("git+") || source.startsWith("https://") || source.startsWith("http://") || source.startsWith("ssh://") || source.startsWith("git@");
    }

    static function isZipSource(source:String):Bool {
        return source.split("?")[0].split("#")[0].toLowerCase().endsWith(".zip");
    }

    static function tempDirectory():String {
        ensurePackageDirectory();
        var path = packageHome() + "/tmp-" + Std.string(Date.now().getTime()) + "-" + Std.random(1000000000);
        sys.FileSystem.createDirectory(path);
        return path;
    }

    static function checkedCommand(command:String, args:Array<String>):Void {
        if (Sys.command(command, args) != 0) throw command + " failed";
    }

    static function unpackZip(file:String, destination:String):Void {
        var input = File.read(file, true);
        var entries:List<haxe.zip.Entry>;
        try { entries = haxe.zip.Reader.readZip(input); } catch (e:Dynamic) { input.close(); throw e; }
        input.close();
        var total:Float = 0;
        var unpacked:Float = 0;
        for (entry in entries) {
            total += entry.fileSize;
            if (entry.fileSize < 0 || total > 536870912) throw "ZIP exceeds extraction limit";
            if (!normalize(entry.fileName).endsWith("/")) unpacked += entry.fileSize;
        }
        PackageView.message("EXTRACT", "Unpacking archive");
        var progress = new PackageProgress("Extract", unpacked);
        try {
            for (entry in entries) {
                var name = normalize(entry.fileName);
                var directory = name.endsWith("/");
                if (directory) name = name.substr(0, name.length - 1);
                for (part in name.split("/")) {
                    if (part == "" || part == "." || part == ".." || ! (~/^[A-Za-z0-9_. @+()-]+$/).match(part) || part.endsWith(".") || part.endsWith(" ")) throw "Unsafe ZIP entry: " + name;
                    if ((~/^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$/i).match(part.split(".")[0])) throw "Unsafe ZIP entry: " + name;
                }
                var target = destination + "/" + name;
                if (directory) sys.FileSystem.createDirectory(target);
                else {
                    sys.FileSystem.createDirectory(haxe.io.Path.directory(target));
                    if (sys.FileSystem.exists(target)) throw "Duplicate ZIP entry: " + name;
                    var bytes = haxe.zip.Reader.unzip(entry);
                    if (bytes.length != entry.fileSize) throw "ZIP entry size mismatch: " + name;
                    File.saveBytes(target, bytes);
                    progress.advance(bytes.length);
                }
            }
            progress.finish();
        } catch (e:Dynamic) {
            progress.fail();
            throw e;
        }
    }

    static function hasManifest(path:String):Bool {
        return sys.FileSystem.exists(manifestPath(path)) || sys.FileSystem.exists(legacyManifestPath(path));
    }

    static function fetchSource(source:String, base:String, destination:String):Void {
        if (isZipSource(source) && !source.startsWith("git+")) {
            var tmp = tempDirectory();
            try {
                var archive = source;
                if (PackageUrlPolicy.archiveAllowed(source, Sys.getEnv("EPSILON_REGISTRY"))) {
                    archive = tmp + "/package.zip";
                    PackageView.message("DOWNLOAD", PackageUrlPolicy.localOrigin(source) != null
                        ? "Fetching archive from local registry" : "Fetching archive over HTTPS");
                    PackageDownload.fetch(source, archive);
                } else if (isGitSource(source)) throw "ZIP downloads require HTTPS or the selected 127.0.0.1 registry";
                else if (!haxe.io.Path.isAbsolute(archive)) archive = base + "/" + archive;
                var extracted = tmp + "/content";
                sys.FileSystem.createDirectory(extracted);
                unpackZip(archive, extracted);
                var root = extracted;
                if (!hasManifest(root)) {
                    var children = sys.FileSystem.readDirectory(root);
                    if (children.length == 1 && sys.FileSystem.isDirectory(root + "/" + children[0])) root += "/" + children[0];
                }
                if (!hasManifest(root)) throw "ZIP has no build.json";
                if (!copyDirectory(root, destination)) throw "Cannot copy ZIP package";
            } catch (e:Dynamic) { removeDirectory(tmp); throw e; }
            removeDirectory(tmp);
        } else if (isGitSource(source)) {
            var url = source.startsWith("git+") ? source.substr(4) : source;
            PackageView.message("CLONE", "Fetching Git repository");
            var args = ["clone", "--depth", "1"];
            if (PackageConsole.live()) args.push("--progress");
            else args.push("--quiet");
            var split = url.lastIndexOf("#");
            if (split >= 0) {
                var ref = url.substr(split + 1);
                if (!(~/^[A-Za-z0-9][A-Za-z0-9._\/-]*$/).match(ref)) throw "Invalid Git ref";
                args.push("--branch"); args.push(ref); url = url.substr(0, split);
            }
            if (!isGitSource(url) || url.startsWith("git+")) throw "Unsupported Git URL";
            args.push("--"); args.push(url); args.push(destination);
            checkedCommand("git", args);
        } else {
            var path = haxe.io.Path.isAbsolute(source) ? source : base + "/" + source;
            if (!sys.FileSystem.exists(path) || !sys.FileSystem.isDirectory(path)) throw "Local package not found: " + path;
            if (!copyDirectory(path, destination)) throw "Cannot copy package";
        }
    }

    public static function installNamed(spec:String):Bool {
        try {
            if (isGitSource(spec) || isZipSource(spec) || sys.FileSystem.exists(spec)) {
                var source = spec;
                if (!isGitSource(source)) source = normalize(sys.FileSystem.fullPath(source));
                var tmp = tempDirectory();
                var name:String = null;
                try {
                    fetchSource(source, projectRoot(), tmp + "/package");
                    var manifest = readManifest(tmp + "/package");
                    if (manifest == null) throw "Package has no valid build.json";
                    name = Reflect.field(manifest, "name");
                    if (!validPackageName(name)) throw "Invalid package name in manifest";
                    var ok = addPrepared(name, source, tmp + "/package");
                    removeDirectory(tmp);
                    return ok;
                } catch (e:Dynamic) { removeDirectory(tmp); throw e; }
            }
            var name = spec.replace("==", "@").split("@")[0];
            if (spec == name && validPackageName(name) && sys.FileSystem.exists(packageStore() + "/" + name))
                return add(name);
            return add(name, registrySource(spec));
        } catch (e:Dynamic) { PackageView.error('$e'); return false; }
    }

    public static function path(?name:String):Bool {
        if (name != null && !validPackageName(name)) return false;
        Sys.println(packageStore() + (name == null ? "" : "/" + name));
        return true;
    }

    public static function listGlobal():Bool {
        try { return PackageCatalog.globalPackages(packageStore()); }
        catch (e:Dynamic) { return PackageView.error(e); }
    }

    static function installPackage(name:String, source:String, root:String, sourceBase:String, visited:Map<String, String>, ?prepared:String):Bool {
        if (!validPackageName(name)) {
            PackageView.error('invalid package name "${name}"; use letters, digits, and underscores.');
            return false;
        }
        if (source.startsWith("registry:")) {
            try { source = registrySource(name + (source.substr(9) == "latest" ? "" : "@" + source.substr(9))); } catch (e:Dynamic) { Sys.println(Std.string(e)); return false; }
        }
        var destination = normalize(packageStore() + "/" + name);
        var useGlobal = source == "global:";
        if (useGlobal) {
            if (!sys.FileSystem.exists(destination) || !sys.FileSystem.isDirectory(destination) || !hasManifest(destination)) {
                PackageView.error('$name is not installed globally. Use epsilon pkg add $name <source> first.');
                return false;
            }
            var marker = destination + "/.epsilon-source";
            if (sys.FileSystem.exists(marker)) source = File.getContent(marker);
        }
        if (visited.exists(name)) {
            if (visited.get(name) == source) return true;
            PackageView.error('conflicting sources for $name');
            return false;
        }
        visited.set(name, source);

        if (!sys.FileSystem.exists(destination)) {
            ensurePackageDirectory();
            try {
                PackageView.message("RESOLVE", name);
                if (prepared != null) {
                    // Temporary and final paths are in the same package home.
                    // Keep original source metadata and avoid a second fetch.
                    PackageView.message("INSTALL", name + " (prepared package)");
                    try {
                        sys.FileSystem.rename(prepared, destination);
                    } catch (moveError:Dynamic) {
                        if (sys.FileSystem.exists(destination)) throw moveError;
                        if (!copyDirectory(prepared, destination)) throw "Cannot install prepared package";
                    }
                } else fetchSource(source, sourceBase, destination);
            } catch (e:Dynamic) {
                removeDirectory(destination);
                PackageView.error('$e');
                return false;
            }

            PackageView.message("INSTALL", "Checking manifest for " + name);
            if (!hasManifest(destination) || readManifest(destination) == null) { removeDirectory(destination); PackageView.error("Package has no valid manifest"); return false; }
            File.saveContent(destination + "/.epsilon-source", source);
            PackageView.message("FETCHED", name);
        } else {
            var marker = destination + "/.epsilon-source";
            if (!useGlobal && (!sys.FileSystem.exists(marker) || File.getContent(marker) != source)) {
                PackageView.error('cached $name has an unknown or different source. Remove its cache manually before switching versions.');
                return false;
            }
            PackageView.message("CACHED", name);
        }

        var packageManifest = readManifest(destination);
        if (packageManifest == null || Reflect.field(packageManifest, "name") != name) {
            PackageView.error('invalid manifest or mismatched package name for $name');
            return false;
        }
        if (packageManifest != null) {
            var dependencies = Reflect.field(packageManifest, "dependencies");
            if (dependencies != null) {
                for (dependencyName in Reflect.fields(dependencies)) {
                    var dependencySource = Reflect.field(dependencies, dependencyName);
                    if (!Std.isOfType(dependencySource, String)) {
                        PackageView.error('dependency ${dependencyName} in ${name} must have a string source.');
                        return false;
                    }
                    if (!installPackage(dependencyName, cast dependencySource, root, destination, visited)) return false;
                }
            }
        }
        return true;
    }

    public static function init(name:String):Bool {
        var root = projectRoot();
        if (sys.FileSystem.exists(manifestPath(root)) || sys.FileSystem.exists(legacyManifestPath(root))) {
            PackageView.error('${manifestName} or legacy ${legacyManifestName} already exists.');
            return false;
        }
        if (name == null || name.length == 0) {
            var folder = root;
            while (folder.length > 1 && folder.endsWith("/")) folder = folder.substr(0, folder.length - 1);
            name = haxe.io.Path.withoutDirectory(folder);
        }
        if (!validPackageName(name)) {
            PackageView.error('invalid project name "${name}"; use letters, digits, and underscores.');
            return false;
        }

        var manifest = {
            name: name,
            version: "0.1.0",
            entry: "Main.eps",
            main: "Main",
            dependencies: {}
        };
        if (!writeManifest(root, manifest)) return false;
        PackageView.message("CREATED", name + " -> " + manifestName);
        return true;
    }

    public static function loadProjectManifest():Dynamic {
        return readManifest(projectRoot());
    }

    public static function add(name:String, ?source:String):Bool {
        return addPrepared(name, source, null);
    }

    static function addPrepared(name:String, source:Null<String>, prepared:Null<String>):Bool {
        var root = projectRoot();
        var manifest = readManifest(root);
        if (manifest == null) {
            PackageView.error('no ${manifestName} found; run "epsilon init" first.');
            return false;
        }
        if (!validPackageName(name)) {
            PackageView.error('invalid package name "${name}"; use letters, digits, and underscores.');
            return false;
        }
        if (source == null || source == "--global") source = "global:";
        var visited:Map<String, String> = new Map();
        if (!installPackage(name, source, root, root, visited, prepared)) return false;

        var dependencies = Reflect.field(manifest, "dependencies");
        if (dependencies == null) dependencies = {};
        Reflect.setField(dependencies, name, source);
        Reflect.setField(manifest, "dependencies", dependencies);
        if (!writeManifest(root, manifest)) return false;
        PackageView.message("ADDED", name + " -> " + manifestName);
        return true;
    }

    public static function install():Bool {
        var root = projectRoot();
        var manifest = readManifest(root);
        if (manifest == null) {
            PackageView.error('no ${manifestName} found; run "epsilon init" first.');
            return false;
        }
        var dependencies = Reflect.field(manifest, "dependencies");
        if (dependencies == null || Reflect.fields(dependencies).length == 0) {
            PackageView.message("OK", "No dependencies to install.");
            return true;
        }
        var visited:Map<String, String> = new Map();
        for (name in Reflect.fields(dependencies)) {
            var source = Reflect.field(dependencies, name);
            if (!Std.isOfType(source, String)) {
                PackageView.error('dependency ${name} must have a string source.');
                return false;
            }
            if (!installPackage(name, cast source, root, root, visited)) return false;
        }
        PackageView.message("OK", "All dependencies are installed.");
        return true;
    }

    public static function list():Bool {
        try { return PackageCatalog.projectPackages(projectRoot(), packageStore()); }
        catch (e:Dynamic) { return PackageView.error(e); }
    }

    public static function remove(name:String):Bool {
        var root = projectRoot();
        var manifest = readManifest(root);
        if (manifest == null) {
            PackageView.error('no ${manifestName} found; run "epsilon init" first.');
            return false;
        }
        if (!validPackageName(name)) {
            PackageView.error('invalid package name "${name}".');
            return false;
        }
        var dependencies = Reflect.field(manifest, "dependencies");
        if (dependencies == null || !Reflect.hasField(dependencies, name)) {
            PackageView.error('${name} is not a project dependency.');
            return false;
        }
        Reflect.deleteField(dependencies, name);
        Reflect.setField(manifest, "dependencies", dependencies);
        if (!writeManifest(root, manifest)) return false;
        PackageView.message("REMOVED", name + " (shared cache kept)");
        return true;
    }

    public static function resolveImport(importPath:String):String {
        if (importPath == null || importPath.startsWith("std.")) return null;
        var parts = importPath.split(".");
        if (parts.length < 2 || !validPackageName(parts[0])) return null;
        for (part in parts) if (!validPackageName(part)) return null;
        var packageRoot = normalize(packageStore() + "/" + parts[0]);
        var modulePath = parts.slice(1).join("/") + ".eps";
        var sourcePath = normalize(packageRoot + "/src/" + modulePath);
        if (sys.FileSystem.exists(sourcePath)) return sourcePath;
        var rootPath = normalize(packageRoot + "/" + modulePath);
        if (sys.FileSystem.exists(rootPath)) return rootPath;
        return null;
    }
}