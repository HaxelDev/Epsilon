package compiler;

enum Severity {
    Error;
    Warning;
}

class CompilerError {
    public static var collecting:Bool = false;
    public static var count:Int = 0;
    public static function begin():Void { count = 0; collecting = true; }
    public static function finish():Bool { collecting = false; if (count > 0) Sys.println('Compilation stopped: $count error(s).'); return count == 0; }
    public var message:String;
    public var file:String;
    public var line:Int;
    public var column:Int;
    public var className:String;
    public var functionName:String;
    public var symbol:String;
    public var source:String;
    public var severity:Severity;

    public function new(
        message:String,
        ?file:String,
        ?line:Int,
        ?column:Int,
        ?className:String,
        ?functionName:String,
        ?symbol:String,
        ?source:String,
        ?severity:Severity
    ) {
        this.message = message;
        this.file = file != null ? file : "<unknown>";
        this.line = line != null ? line : -1;
        this.column = column != null ? column : -1;
        this.className = className;
        this.functionName = functionName;
        this.symbol = symbol;
        this.source = source != null ? source : "";
        this.severity = severity != null ? severity : Severity.Error;
    }

    public function report():Void {
        var out:Array<String> = [];

        var colorStart = "";
        var colorEnd = "\033[0m";
        var severityLabel = "";

        switch (severity) {
            case Error:
                colorStart = "\033[31m";
                severityLabel = "<ERROR>";
            case Warning:
                colorStart = "\033[33m";
                severityLabel = "<WARNING>";
        }

        out.push(colorStart + severityLabel + colorEnd + ': ${message}');
        if (className != null) out.push('  in class ${className}');
        if (functionName != null) out.push('  in function ${functionName}');
        if (line > 0) out.push('  at ${file}:${line}:${column}');

        if (line > 0 && source != "") {
            var lines = source.split("\n");
            if (line - 1 < lines.length) {
                var codeLine = lines[line - 1];

                var width = Std.string(lines.length).length;
                var lineStr = padNumber(line, width);

                var prefix = '  ${lineStr} | ';
                out.push(prefix + codeLine);

                var caret = buildCaret(prefix.length, column, symbol);
                out.push(caret);
            }
        }

        for (l in out) Sys.println(l);

        if (severity == Severity.Error) {
            if (collecting) { count++; throw this; }
            Sys.exit(1);
        }
    }

    function padNumber(n:Int, width:Int):String {
        var s = Std.string(n);
        while (s.length < width) s = " " + s;
        return s;
    }

    function repeat(s:String, count:Int):String {
        var r = "";
        for (i in 0...count) r += s;
        return r;
    }

    function buildCaret(prefixLen:Int, column:Int, symbol:String):String {
        var start = Std.int(Math.max(0, column - 2));
        var len = (symbol != null && symbol.length > 0) ? symbol.length : 1;

        var caret = "";
        caret += repeat(" ", prefixLen);
        caret += repeat(" ", start);
        caret += repeat("~", len);
        caret += "^";

        return caret;
    }
}
