package core;

import haxe.io.Path;
import sys.FileSystem;
using StringTools;

/** Shared build/runtime native library layout. No system DLL guessing. */
@:access(core.PackageManager)
class NativeLibrary {
    static final directories = ["native","bin","libs"];

    public static function expand(path:String, target:String):String {
        if (path.indexOf("{")<0) return path;
        var platform=RuntimeTarget.os(target);
        path=path.replace("{target}",target).replace("{platform}",platform)
            .replace("{arch}",RuntimeTarget.arch(target));
        return path.replace("{libprefix}",platform=="windows"?"":"lib")
            .replace("{libext}",platform=="windows"?"dll":(platform=="macos"?"dylib":"so"));
    }

    static function validPart(value:String):Bool {
        return value!="." && value!=".." && ~/^[A-Za-z0-9_][A-Za-z0-9_.-]*$/.match(value);
    }

    static function validLogical(value:String):Bool {
        return validPart(value) && value.indexOf(".")<0;
    }

    static function logicalName(file:String):String {
        var lower=file.toLowerCase();
        var name:String;
        if (lower.endsWith(".dll")) name=file.substr(0,file.length-4);
        else if (lower.endsWith(".so")) name=file.substr(0,file.length-3);
        else if (lower.endsWith(".dylib")) name=file.substr(0,file.length-6);
        else return null;
        if (!lower.endsWith(".dll") && name.startsWith("lib")) name=name.substr(3);
        return validLogical(name)?name:null;
    }

    static function nativeFile(path:String, target:String):String {
        RuntimeTarget.requireTarget(RuntimeTarget.inspectPath(path,true),target,path);
        return FileSystem.fullPath(path);
    }

    /** The same ordered lookup is used on the destination and at export time.
        Canonical ABI-specific files take precedence over older OS/flat layouts.
        Existing explicit nested/placeholder paths continue to be literal. */
    public static function resolveInPackage(root:String, relative:String, target:String):String {
        target=RuntimeTarget.parse(target);
        var original=relative;
        relative=expand(relative,target);
        var parts=relative.split("/");
        for (part in parts) if (!validPart(part)) throw "Invalid package native library path: "+relative;
        var candidates:Array<String> = [];
        var logical:String=null;
        if (original.indexOf("{")<0) {
            if (parts.length==1 && validLogical(parts[0])) logical=parts[0];
            else if (parts.length==1 || (parts.length==2 && directories.indexOf(parts[0])>=0))
                logical=logicalName(parts[parts.length-1]);
        }
        if (logical!=null) {
            var name=RuntimeTarget.libraryName(logical,target);
            for (folder in [target,RuntimeTarget.os(target)]) {
                for (dir in directories) candidates.push(dir+"/"+folder+"/"+name);
            }
            // Flat fallback for legacy packages. Prefer the originally requested
            // folder if it names a file for the selected OS.
            if (parts.length==2) candidates.push(parts[0]+"/"+name);
            for (dir in directories) candidates.push(dir+"/"+name);
            candidates.push(name);
            if ((parts[parts.length-1]==name || (RuntimeTarget.os(target)=="windows" && parts[parts.length-1].toLowerCase()==name.toLowerCase())) && candidates.indexOf(relative)<0) candidates.push(relative);
        } else candidates.push(relative);
        for (candidate in candidates) {
            var file=Path.join([root,candidate]);
            if (FileSystem.exists(file) && !FileSystem.isDirectory(file))
                return nativeFile(file,target); // Do not conceal a malformed higher priority file.
        }
        throw "Native library not found for "+target+": "+root+"/"+original+
            "\nSearched: "+candidates.join(", ");
    }

    public static function resolve(path:String):String {
        var target=RuntimeTarget.hostTarget();
        if (!path.startsWith("package:")) {
            path=expand(path,target);
            // System loader names such as libc.so.6 may not be filesystem paths.
            // Keep the OS's search behavior for those names.
            return FileSystem.exists(path) && !FileSystem.isDirectory(path) ? nativeFile(path,target) : path;
        }
        var relative=path.substr(8);
        var slash=relative.indexOf("/");
        if (slash<=0 || slash==relative.length-1) throw "Invalid package native library path: "+path;
        var name=relative.substr(0,slash);
        if (!(~/^[A-Za-z_][A-Za-z0-9_]*$/.match(name))) throw "Invalid package name: "+name;
        relative=relative.substr(slash+1);
        var local=Path.directory(Sys.programPath())+"/libs/"+name;
        // A bundled package is self-contained, never silently pull native
        // dependencies for it from another version in the global cache.
        if (FileSystem.exists(local)) return resolveInPackage(local,relative,target);
        return resolveInPackage(PackageManager.packageStore()+"/"+name,relative,target);
    }

    /** Optional manifest nativeLibraries array declares libraries required for
        each target. Catch missing/wrong ABI before replacing a distribution. */
    public static function validateManifest(root:String, manifest:Dynamic, target:String):Void {
        var value:Dynamic=Reflect.field(manifest,"nativeLibraries");
        if (value==null) return;
        if (!Std.isOfType(value,Array)) throw "nativeLibraries must be an array of names: "+root;
        var names:Array<Dynamic> = cast value;
        for (name in names) {
            if (!Std.isOfType(name,String) || !validLogical(cast name))
                throw "Invalid nativeLibraries entry: "+Std.string(name);
            resolveInPackage(root,cast name,target);
        }
    }

    /** Used only under bin/, libs/, native/ to prune platform folders. */
    public static function includeDirectory(name:String,target:String):Bool {
        if (RuntimeTarget.isTargetName(name)) return name==target;
        if (["windows","linux","macos"].indexOf(name)>=0) return name==RuntimeTarget.os(target);
        return true;
    }

    public static function isSharedFile(name:String):Bool {
        var lower=name.toLowerCase();
        return lower.endsWith(".dll") || lower.endsWith(".dylib") || lower.endsWith(".so")
            || ~/\.so\.[0-9]+(\.[0-9]+)*$/.match(lower);
    }

    public static function includeFile(name:String,target:String):Bool {
        var lower=name.toLowerCase();
        var platform=RuntimeTarget.os(target);
        if (lower.endsWith(".dll") || lower.endsWith(".lib")) return platform=="windows";
        if (lower.endsWith(".dylib")) return platform=="macos";
        if (lower.endsWith(".so") || ~/\.so\.[0-9]+(\.[0-9]+)*$/.match(lower)) return platform=="linux";
        return true;
    }
}
