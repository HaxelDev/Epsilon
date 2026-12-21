package core.json;
import haxe.io.Bytes;
class JsonLexer {
    var source:String;
    var pos:Int = 0;
    public var tokenPos(default,null):Int = 0;
    public function new(source:String) this.source = source;
    function peek():String return source.charAt(pos);
    function take():String return source.charAt(pos++);
    public function fail(message:String, ?at:Int):Dynamic {
        var line = 1; var column = 1;
        for (i in 0...(at == null ? pos : at)) {
            if (source.charAt(i) == "\n") { line++; column = 1; } else column++;
        }
        throw 'JSON error at $line:$column: $message';
    }
    function digit(c:String):Bool return c.length == 1 && c.charCodeAt(0) >= 48 && c.charCodeAt(0) <= 57;
    function hex():Int {
        var n = 0;
        for (_ in 0...4) {
            var c = take(); var k = "0123456789abcdef".indexOf(c.toLowerCase());
            if (c == "" || k < 0) fail("Invalid Unicode escape");
            n = n * 16 + k;
        }
        return n;
    }
    function unicode(n:Int):String {
        var b = new haxe.io.BytesBuffer();
        if (n < 128) b.addByte(n);
        else if (n < 2048) { b.addByte(192 | (n >> 6)); b.addByte(128 | (n & 63)); }
        else if (n < 65536) { b.addByte(224 | (n >> 12)); b.addByte(128 | ((n >> 6) & 63)); b.addByte(128 | (n & 63)); }
        else { b.addByte(240 | (n >> 18)); b.addByte(128 | ((n >> 12) & 63)); b.addByte(128 | ((n >> 6) & 63)); b.addByte(128 | (n & 63)); }
        return b.getBytes().toString();
    }
    function text():String {
        var out = new StringBuf();
        while (pos < source.length) {
            var c = take();
            if (c == '"') return out.toString();
            if (c.charCodeAt(0) < 32) fail("Unescaped control character", pos-1);
            if (c != "\\") { out.add(c); continue; }
            switch (take()) {
                case '"': out.add('"'); case "\\": out.add("\\"); case "/": out.add("/");
                case "b": out.addChar(8); case "f": out.addChar(12); case "n": out.add("\n"); case "r": out.add("\r"); case "t": out.add("\t");
                case "u":
                    var n = hex();
                    if (n >= 0xD800 && n <= 0xDBFF) {
                        if (take() != "\\" || take() != "u") fail("Expected low surrogate");
                        var low = hex(); if (low < 0xDC00 || low > 0xDFFF) fail("Invalid low surrogate");
                        n = 0x10000 + ((n - 0xD800) << 10) + low - 0xDC00;
                    } else if (n >= 0xDC00 && n <= 0xDFFF) fail("Unexpected low surrogate");
                    out.add(unicode(n));
                default: fail("Invalid string escape");
            }
        }
        return fail("Unterminated string");
    }
    function number():JsonToken {
        var start = pos;
        if (peek() == "-") pos++;
        if (peek() == "0") pos++; else { if (!digit(peek())) fail("Expected digit"); while (digit(peek())) pos++; }
        if (peek() == ".") { pos++; if (!digit(peek())) fail("Expected fraction digit"); while (digit(peek())) pos++; }
        if (peek() == "e" || peek() == "E") { pos++; if (peek() == "+" || peek() == "-") pos++; if (!digit(peek())) fail("Expected exponent digit"); while (digit(peek())) pos++; }
        var n = Std.parseFloat(source.substring(start,pos));
        if (!Math.isFinite(n)) fail("Number out of range",start);
        return Number(n);
    }
    function literal(word:String, token:JsonToken):JsonToken {
        if (source.substr(pos,word.length) != word) return fail("Invalid literal");
        pos += word.length; return token;
    }
    public function next():JsonToken {
        while (peek() == " " || peek() == "\t" || peek() == "\r" || peek() == "\n") pos++;
        tokenPos = pos;
        if (pos >= source.length) return End;
        return switch (peek()) {
            case "{": pos++; LBrace; case "}": pos++; RBrace;
            case "[": pos++; LBracket; case "]": pos++; RBracket;
            case ":": pos++; Colon; case ",": pos++; Comma;
            case '"': pos++; Text(text());
            case "t": literal("true",TrueValue); case "f": literal("false",FalseValue); case "n": literal("null",NullValue);
            default: if (peek() == "-" || digit(peek())) number() else fail("Unexpected character");
        };
    }
}
