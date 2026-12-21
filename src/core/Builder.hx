package core;

import sys.io.File;
import sys.FileSystem;
import haxe.io.Bytes;

@:access(core.PackageManager)
class Builder {
    static function u16(b:Bytes, p:Int):Int {
        return b.get(p) | (b.get(p + 1) << 8);
    }

    static function subsystem(b:Bytes):Int {
        if (b.length < 64 || u16(b, 0) != 0x5A4D) throw "Invalid Windows executable (MZ)";
        var pe = b.getInt32(60);
        if (pe < 64 || pe > b.length - 94 || b.getInt32(pe) != 0x4550) throw "Invalid PE header";
        var opt = pe + 24;
        var optSize = u16(b, pe + 20);
        if (optSize < 70 || optSize > b.length - opt) throw "Invalid PE optional header";
        var magic = u16(b, opt);
        if (magic != 0x10B && magic != 0x20B) throw "Unsupported PE format";
        return opt + 68;
    }

    static function copyTree(source:String, dest:String):Void {
        FileSystem.createDirectory(dest);
        for (name in FileSystem.readDirectory(source)) {
            var from = source + "/" + name;
            var to = dest + "/" + name;
            if (FileSystem.isDirectory(from)) copyTree(from, to);
            else File.copy(from, to);
        }
    }

    static function copyNativeTree(source:String, dest:String, target:String):Void {
        FileSystem.createDirectory(dest);
        for (name in FileSystem.readDirectory(source)) {
            var from=source+"/"+name;
            var to=dest+"/"+name;
            if (FileSystem.isDirectory(from)) {
                if (NativeLibrary.includeDirectory(name,target)) copyNativeTree(from,to,target);
            } else if (NativeLibrary.includeFile(name,target)) File.copy(from,to);
        }
    }

    static function copyPackage(name:String, dest:String, visited:Map<String,Bool>, target:String):Void {
        if (!(~/^[A-Za-z_][A-Za-z0-9_]*$/.match(name))) throw "Invalid package name: " + name;
        if (visited.exists(name)) return;
        visited.set(name, true);
        var root = PackageManager.packageStore() + "/" + name;
        if (!FileSystem.exists(root) || !FileSystem.isDirectory(root)) throw "Missing package: " + name;
        var manifest = PackageManager.readManifest(root);
        if (manifest == null) throw "Missing package manifest: " + name;
        NativeLibrary.validateManifest(root,manifest,target);
        var packageDest=dest+"/"+name;
        FileSystem.createDirectory(packageDest);
        for (folder in ["native","bin","libs","assets"]) {
            var source = root + "/" + folder;
            if (!FileSystem.exists(source) || !FileSystem.isDirectory(source)) continue;
            if (folder=="assets") copyTree(source,packageDest+"/"+folder);
            else copyNativeTree(source,packageDest+"/"+folder,target);
        }
        // Support older packages that store a shared library at their root.
        for (file in FileSystem.readDirectory(root)) {
            var from=root+"/"+file;
            if (!FileSystem.isDirectory(from) && NativeLibrary.isSharedFile(file) && NativeLibrary.includeFile(file,target))
                File.copy(from,packageDest+"/"+file);
        }
        NativeLibrary.validateManifest(packageDest,manifest,target);
        var deps = Reflect.field(manifest, "dependencies");
        if (deps != null) for (dep in Reflect.fields(deps)) copyPackage(dep, dest, visited,target);
    }

    static function removeTree(path:String):Void {
        if (!FileSystem.exists(path)) return;
        if (FileSystem.isDirectory(path)) {
            for (name in FileSystem.readDirectory(path)) removeTree(path + "/" + name);
            FileSystem.deleteDirectory(path);
        } else FileSystem.deleteFile(path);
    }

    public static function bundleStandalone(runner:String, bc:ByteCode, output:String, noConsole:Bool, packages:Array<String>, ?target:String):String {
        target = RuntimeTarget.parse(target,runner);
        output = RuntimeTarget.outputName(output, target);
        var absolute = FileSystem.absolutePath(output);
        var exe = haxe.io.Path.withoutDirectory(absolute);
        var folder = haxe.io.Path.directory(absolute) + "/" + (RuntimeTarget.os(target) == "windows" ? haxe.io.Path.withoutExtension(exe) : exe);
        // Never replace a folder containing the selected template or running compiler.
        var root = haxe.io.Path.normalize(FileSystem.absolutePath(folder)) + "/";
        if (Sys.systemName() == "Windows") root = root.toLowerCase();
        for (path in [runner, Sys.programPath()]) {
            var key = haxe.io.Path.normalize(FileSystem.fullPath(path));
            if (Sys.systemName() == "Windows") key = key.toLowerCase();
            if (StringTools.startsWith(key, root)) throw "Distribution would replace a runtime: " + folder;
        }
        var temp = folder + ".epsilon-tmp";
        var backup = folder + ".epsilon-backup";
        var marker = "/.epsilon-distribution";
        if (FileSystem.exists(folder) && (!FileSystem.isDirectory(folder) || !FileSystem.exists(folder + marker)))
            throw "Refusing to replace unmanaged directory: " + folder;
        if (FileSystem.exists(temp) || FileSystem.exists(backup)) throw "Previous build temporary or backup directory exists: " + folder;
        var manifest = PackageManager.loadProjectManifest();
        if (manifest != null) {
            var deps = Reflect.field(manifest, "dependencies");
            if (deps != null) for (name in Reflect.fields(deps)) if (packages.indexOf(name) < 0) packages.push(name);
        }
        var backedUp = false;
        try {
            FileSystem.createDirectory(temp);
            var visited:Map<String,Bool> = new Map();
            for (name in packages) copyPackage(name, temp + "/libs", visited,target);
            if (FileSystem.exists("assets") && FileSystem.isDirectory("assets")) copyTree("assets", temp + "/assets");
            if (RuntimeTarget.os(target) == "macos") {
                // Preserve Mach-O bytes and any existing code signature.
                var runtime = checkedRunner(runner, target);
                var payload = bc.encode();
                ByteCode.decode(payload);
                File.saveBytes(temp + "/" + exe, runtime);
                File.saveBytes(temp + "/" + exe + ".epsilon.ebc", payload);
                RuntimeTarget.makeExecutable(temp + "/" + exe, target);
            } else bundle(runner, bc, temp + "/" + exe, noConsole, target);
            File.saveContent(temp + marker, "Epsilon standalone distribution\n");
            if (FileSystem.exists(folder)) {
                FileSystem.rename(folder, backup);
                backedUp = true;
            }
            FileSystem.rename(temp, folder);
        } catch (e:Dynamic) {
            if (backedUp && !FileSystem.exists(folder)) try { FileSystem.rename(backup, folder); } catch (_:Dynamic) {}
            try { removeTree(temp); } catch (_:Dynamic) {}
            throw "Standalone build failed: " + Std.string(e);
        }
        if (backedUp) try { removeTree(backup); } catch (_:Dynamic) {
            Sys.println("Warning: previous distribution retained at " + backup);
        }
        Sys.println("Portable distribution: " + folder);
        return folder + "/" + exe;
    }

    static function checkedRunner(path:String, target:String):Bytes {
        if (!FileSystem.exists(path) || FileSystem.isDirectory(path)) throw "Runtime executable not found: " + path;
        var bytes = File.getBytes(path);
        RuntimeTarget.requireTarget(RuntimeTarget.inspect(bytes),target,path);
        if (RuntimeTarget.hasEmbeddedPayload(bytes) || FileSystem.exists(path + ".epsilon.ebc"))
            throw "Use a clean Epsilon compiler/runtime, not an already built program";
        return bytes;
    }

    public static function bundle(vmRunnerPath:String, bytecode:ByteCode, outputPath:String, noConsole:Bool = false, ?target:String):Void {
        target = RuntimeTarget.parse(target,vmRunnerPath);
        if (RuntimeTarget.os(target) == "macos") throw "macOS builds require a standalone distribution";
        outputPath = RuntimeTarget.outputName(outputPath, target);
        if (!FileSystem.exists(vmRunnerPath) || FileSystem.isDirectory(vmRunnerPath)) throw "Runtime executable not found: " + vmRunnerPath;
        var runner = FileSystem.fullPath(vmRunnerPath);
        var output = FileSystem.absolutePath(outputPath);
        var parent = haxe.io.Path.directory(output);
        if (!FileSystem.exists(parent)) FileSystem.createDirectory(parent);
        output = FileSystem.fullPath(parent) + "/" + haxe.io.Path.withoutDirectory(output);
        if (FileSystem.exists(output)) output = FileSystem.fullPath(output);
        var runnerKey = haxe.io.Path.normalize(runner);
        var outputKey = haxe.io.Path.normalize(output);
        var selfKey = haxe.io.Path.normalize(FileSystem.fullPath(Sys.programPath()));
        if (Sys.systemName() == "Windows") {
            runnerKey = runnerKey.toLowerCase(); outputKey = outputKey.toLowerCase(); selfKey = selfKey.toLowerCase();
        }
        if (runnerKey == outputKey || selfKey == outputKey) throw "Cannot overwrite the compiler runtime";
        if (FileSystem.exists(output) && FileSystem.isDirectory(output)) throw "Output is a directory";
        var bytes = checkedRunner(runner, target);
        if (RuntimeTarget.os(target) == "windows") {
            var offset = subsystem(bytes);
            bytes.set(offset, noConsole ? 2 : 3);
            bytes.set(offset + 1, 0);
            // Clear PE checksum: the image and overlay are being modified.
            for (i in 0...4) bytes.set(offset - 4 + i, 0);
        }
        var app = bytecode.encode();
        ByteCode.decode(app);
        var temp = output + ".epsilon-tmp";
        var backup = output + ".epsilon-backup";
        if (FileSystem.exists(temp) || FileSystem.exists(backup)) throw "Temporary or backup file already exists beside output";
        var stream:sys.io.FileOutput = null;
        var backedUp = false;
        try {
            stream = File.write(temp, true);
            stream.bigEndian = false;
            stream.write(bytes);
            stream.write(app);
            stream.writeInt32(app.length);
            stream.close();
            stream = null;
            RuntimeTarget.makeExecutable(temp, target);
            if (FileSystem.exists(output)) {
                FileSystem.rename(output, backup);
                backedUp = true;
            }
            FileSystem.rename(temp, output);
        } catch (e:Dynamic) {
            if (stream != null) try { stream.close(); } catch (_:Dynamic) {}
            if (FileSystem.exists(temp)) try { FileSystem.deleteFile(temp); } catch (_:Dynamic) {}
            if (backedUp && !FileSystem.exists(output)) try { FileSystem.rename(backup, output); } catch (_:Dynamic) {}
            throw e;
        }
        if (backedUp) try { FileSystem.deleteFile(backup); } catch (_:Dynamic) {
            Sys.println("Warning: previous executable retained at " + backup);
        }
    }
}
