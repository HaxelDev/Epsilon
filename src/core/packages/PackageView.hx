package core.packages;

using StringTools;

/** Console output uses ASCII labels and optional terminal colors. */
class PackageView {
    public static function clean(value:Dynamic, fallback:String = "-"):String {
        if (value == null) return fallback;
        var text = Std.string(value);
        // Never allow package metadata to inject terminal control sequences.
        var result = ~/[\x00-\x1f\x7f]/g.replace(text, " ").trim();
        return result.length == 0 ? fallback : result;
    }

    public static function title(heading:String, ?subtitle:String):Void {
        Sys.println("");
        Sys.println(PackageConsole.paint("  EPM / " + clean(heading), "1;95"));
        Sys.println(PackageConsole.paint("  ------------------------------------------------------------", "90"));
        if (subtitle != null) Sys.println("  " + clean(subtitle));
    }

    public static function info(label:String, value:Dynamic):Void {
        Sys.println("  " + PackageConsole.paint(label.rpad(" ", 16), "96") + clean(value));
    }

    static function statusColor(status:String):String {
        return switch (status) {
            case "OK", "ADDED", "FETCHED", "CACHED", "CREATED", "CREATE", "FORMATTED", "DONE": "92";
            case "ERROR", "INVALID", "FAILED": "91";
            case "MISSING", "REMOVED", "WARN": "93";
            case "RESOLVE", "REGISTRY", "DOWNLOAD", "EXTRACT", "COPY", "CLONE", "INSTALL": "96";
            default: "97";
        };
    }

    public static function message(status:String, value:Dynamic):Void {
        Sys.println("  " + PackageConsole.paint("[" + status + "]", statusColor(status)) + " " + clean(value));
        Sys.stdout().flush();
    }

    public static function error(value:Dynamic):Bool {
        Sys.stderr().writeString("  " + PackageConsole.paint("[ERROR]", "91", true) + " " + clean(value) + "\n");
        return false;
    }

    public static function table(headers:Array<String>, rows:Array<Array<String>>):Void {
        if (rows.length == 0) {
            Sys.println("  No packages found.");
            return;
        }
        var widths:Array<Int> = [];
        for (i in 0...headers.length) {
            var width = headers[i].length;
            for (row in rows) {
                var cell = clean(row[i]);
                if (cell.length > width) width = cell.length;
            }
            // Keep columns aligned without allowing an absurdly long name to
            // expand the entire table. Last column is not truncated.
            widths.push(width > 34 ? 34 : width);
        }
        printRow(headers, widths, true);
        printRow([for (w in widths) "".rpad("-", w)], widths);
        for (row in rows) printRow(row, widths);
    }

    static function printRow(row:Array<String>, widths:Array<Int>, header:Bool = false):Void {
        var line = "  ";
        for (i in 0...widths.length) {
            var cell = clean(row[i]);
            if (i == widths.length - 1) line += cell;
            else {
                if (cell.length > widths[i]) cell = cell.substr(0, widths[i] - 3) + "...";
                line += cell.rpad(" ", widths[i] + 3);
            }
        }
        Sys.println(header ? PackageConsole.paint(line, "1;96") : line);
    }
}
