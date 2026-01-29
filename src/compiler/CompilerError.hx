package compiler;

enum Severity {
    Error;
    Warning;
}

class CompilerError {
    public var message:String;
    public var file:String;
    public var line:Int;
    public var column:Int;
    public var className:String;
    public var functionName:String;
    public var severity:Severity;

    public function new(
        message:String,
        ?file:String,
        ?line:Int,
        ?column:Int,
        ?className:String,
        ?functionName:String,
        ?severity:Severity
    ) {
        this.message = message;
        this.file = file;
        this.line = if (line != null) line else -1;
        this.column = if (column != null) column else -1;
        this.className = className;
        this.functionName = functionName;
        this.severity = if (severity != null) severity else Severity.Error;
    }

    public function toString():String {
        var parts = [];

        if (file != null && line != -1 && column != -1)
            parts.push('$file:$line:$column');
        else if (line != -1 && column != -1)
            parts.push('Line $line:$column');

        parts.push('${Std.string(severity)}: ${message}</>');

        if (className != null) parts.push('In class ${className}');
        if (functionName != null) parts.push('In function ${functionName}');

        return parts.join(' | ');
    }

    public function report():Void {
        if (severity == Severity.Warning) {
            Console.error('<yellow,u>Warning: ${toString()}</>');
        } else {
            Console.error('<red,u>Error: ${toString()}</>');
        }
        Sys.exit(0);
    }
}
