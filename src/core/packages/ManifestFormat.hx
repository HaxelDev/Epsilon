package core.packages;

import haxe.Json;

using StringTools;

/** Stable ordering of manifest metadata, without discarding unknown fields. */
class ManifestFormat {
    static var preferred = [
        "name", "version", "kind", "description", "author", "authors", "license",
        "homepage", "repository", "keywords", "entry", "main", "out", "target",
        "runner", "standalone", "noConsole", "dependencies"
    ];

    public static function render(data:Dynamic):String {
        var fields = PackageCatalog.sortedFields(data);
        var ordered:Array<String> = [];
        for (key in preferred) if (fields.remove(key)) ordered.push(key);
        for (key in fields) ordered.push(key);
        if (ordered.length == 0) return "{}\n";
        var lines:Array<String> = [];
        for (key in ordered) {
            var value = Reflect.field(data, key);
            var body = key == "dependencies" ? renderDependencies(value) : Json.stringify(value, null, "  ");
            lines.push("  " + Json.stringify(key) + ": " + body.replace("\n", "\n  "));
        }
        return "{\n" + lines.join(",\n") + "\n}\n";
    }

    static function renderDependencies(data:Dynamic):String {
        switch (Type.typeof(data)) {
            case TObject:
                var keys = PackageCatalog.sortedFields(data);
                if (keys.length == 0) return "{}";
                return "{\n" + [for (key in keys) "  " + Json.stringify(key) + ": " + Json.stringify(Reflect.field(data, key))].join(",\n") + "\n}";
            default:
                return Json.stringify(data, null, "  ");
        }
    }
}
