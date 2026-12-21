package core.packages;

import haxe.Json;
import haxe.io.Path;
import sys.FileSystem;
import sys.io.File;

using StringTools;

/** Create a small, conventional library in the current directory. */
class LibraryTemplate {
    public static function create(root:String, name:String):Bool {
        if (name == null || name.length == 0) {
            var path = Path.normalize(root).replace("\\", "/");
            while (path.length > 1 && path.endsWith("/")) path = path.substr(0, path.length - 1);
            name = Path.withoutDirectory(path);
        }
        if (!PackageCatalog.validName(name) ||
            (~/^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$/i).match(name))
            return PackageView.error("Invalid library name; use letters, digits and underscores.");

        var className = [for (part in name.split("_")) if (part.length > 0) part.charAt(0).toUpperCase() + part.substr(1)].join("");
        if (className.length == 0) className = "Library";
        // Keep the module name separate from the package name. Avoid clashing
        // with Main in the included runnable example.
        if (className == "Main" || !(~/^[A-Za-z]/).match(className)) className = "Library" + className;

        var manifest = '{\n'
            + '  "name": ' + Json.stringify(name) + ',\n'
            + '  "version": "0.1.0",\n'
            + '  "kind": "library",\n'
            + '  "description": "",\n'
            + '  "dependencies": {}\n'
            + '}\n';
        var source = 'class $className {\n'
            + '    pub stat fn greet(name: str): str {\n'
            + '        return "Hello, " + name + "!";\n'
            + '    }\n'
            + '}\n';
        var example = 'import $name.$className;\n\n'
            + 'class Main {\n'
            + '    pub stat fn main(): void {\n'
            + '        println($className.greet("Epsilon"));\n'
            + '    }\n'
            + '}\n';
        var readme = '# $name\n\n'
            + 'An Epsilon library.\n\n'
            + '## Installation\n\n'
            + 'From a consumer project with build.json:\n\n'
            + '```sh\nepsilon pkg add $name /path/to/$name\n```\n\n'
            + '## Usage\n\n'
            + '```eps\nimport $name.$className;\n\n'
            + '$className.greet("Epsilon");\n```\n\n'
            + 'See examples/Main.eps for a complete example.\n';

        var files:Array<{path:String, content:String}> = [
            {path:"src/" + className + ".eps", content:source},
            {path:"examples/Main.eps", content:example},
            {path:"README.md", content:readme},
            {path:"build.json", content:manifest}
        ];
        // Check all conflicts before creating any files. Never overwrite an
        // existing manifest, example, README or source module.
        if (FileSystem.exists(root + "/epsilon.json"))
            return PackageView.error("Existing epsilon.json; refusing to overwrite the project.");
        for (dir in ["src", "examples"]) {
            var path = root + "/" + dir;
            if (FileSystem.exists(path) && !FileSystem.isDirectory(path))
                return PackageView.error("Not a directory: " + path);
        }
        for (file in files) {
            if (FileSystem.exists(root + "/" + file.path))
                return PackageView.error("Already exists: " + file.path);
        }

        var created:Array<String> = [];
        try {
            for (file in files) {
                var path = root + "/" + file.path;
                FileSystem.createDirectory(Path.directory(path));
                if (FileSystem.exists(path)) throw "Already exists: " + path;
                File.saveContent(path, file.content);
                created.push(path);
            }
        } catch (e:Dynamic) {
            // Only remove files written by this invocation, not existing dirs.
            for (path in created) {
                try { FileSystem.deleteFile(path); } catch (_:Dynamic) {}
            }
            return PackageView.error("Could not initialize library: " + Std.string(e));
        }
        PackageView.title("NEW LIBRARY", name + " @ 0.1.0");
        for (file in files) PackageView.message("CREATE", file.path);
        Sys.println("");
        Sys.println("  Import: import " + name + "." + className + ";");
        Sys.println("  Add it from another project: epsilon pkg add " + name + ' "' + root + '"');
        return true;
    }
}
