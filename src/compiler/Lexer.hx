package compiler;

using StringTools;

enum TokenType {
    KwdVar;         // var
    KwdFn;          // fn
    KwdStruct;
    KwdClass;       // class
    KwdExtends;     // extends
    KwdOverride;     // ovr
    KwdExtern;       // extern
    KwdNative;       // native
    KwdReturn;      // return
    KwdStat;        // static
    KwdPriv;        // private
    KwdPub;         // public
    KwdIf;          // if
    KwdElse;        // else
    KwdWhile;       // while
    KwdFor;         // for
    KwdIn;          // in
    KwdContinue;    // continue
    KwdBreak;       // break
    KwdTrue;        // true
    KwdFalse;       // false
    KwdThis;        // this
    KwdNew;         // new
    KwdEnum;        // enum
    KwdImport;      // import
    KwdAnd;         // and
    KwdOr;          // or
    KwdXor;         // xor

    // Types
    TypeInt;        // int
    TypeFloat;      // float
    TypeStr;        // str
    TypeBool;       // bool
    TypeVoid;       // void
    TypeDyn;        // dyn
    TypeArray;      // array

    Identifier(name:String); // x, variable, String, Void
    IntLiteral(value:Int);   // 123
    FloatLiteral(value:Float); // 3.14
    BoolLiteral(value:Bool); // true/false
    StringLiteral(value:String); // "text"

    Assign;         // =
    At;             // @
    Colon;          // :
    Semicolon;      // ;
    Comma;          // ,
    Dot;            // .
    LParen;         // (
    RParen;         // )
    LBrace;         // {
    RBrace;         // }
    LBracket;       // [
    RBracket;       // ]
    LAngle;         // <
    RAngle;         // >

    EOF;
    Unknown(char:String);
}

class Token {
    public var type:TokenType;
    public var line:Int;
    public var pos:Int;

    public function new(type:TokenType, line:Int, pos:Int) {
        this.type = type;
        this.line = line;
        this.pos = pos;
    }

    public function toString():String {
        return 'Line $line: $type';
    }
}

class Lexer {
    var source:String;
    var pos:Int = 0;
    var line:Int = 1;
    var col:Int = 1;

    public function new(source:String) {
        this.source = source;
    }

    public function scan():Array<Token> {
        var tokens:Array<Token> = [];

        while (pos < source.length) {
            var char = source.charAt(pos);

            if (char == " " || char == "\t" || char == "\r") {
                advance();
                continue;
            }
            if (char == "\n") {
                line++;
                col = 1;
                advance();
                continue;
            }

            if (char == "/" && source.charAt(pos + 1) == "/") {
                while (pos < source.length && source.charAt(pos) != "\n") advance();
                continue;
            }

            if (char == "f" && source.charAt(pos + 1) == '"') {
                readFormatted(tokens);
                continue;
            }
            switch (char) {
                case "%":
                    if (source.charAt(pos + 1) == "=") { advance(); tokens.push(addToken(Unknown("%="))); }
                    else tokens.push(addToken(Unknown("%")));
                    advance(); continue;
                case "=": 
                    if (source.charAt(pos + 1) == "=") {
                        advance();
                        tokens.push(addToken(Unknown("==")));
                    } else {
                        tokens.push(addToken(Assign));
                    }
                    advance(); continue;
                case "!": 
                    if (source.charAt(pos + 1) == "=") {
                        advance();
                        tokens.push(addToken(Unknown("!=")));
                    } else {
                        tokens.push(addToken(Unknown("!")));
                    }
                    advance(); continue;
                case "<":
                    if (source.charAt(pos + 1) == "=") {
                        advance();
                        tokens.push(addToken(Unknown("<=")));
                    } else {
                        tokens.push(addToken(LAngle));
                    }
                    advance(); continue;
                case ">":
                    if (source.charAt(pos + 1) == "=") {
                        advance();
                        tokens.push(addToken(Unknown(">=")));
                    } else {
                        tokens.push(addToken(RAngle));
                    }
                    advance(); continue;
                case "@": tokens.push(addToken(At)); advance(); continue;
                case ":": tokens.push(addToken(Colon)); advance(); continue;
                case ";": tokens.push(addToken(Semicolon)); advance(); continue;
                case ",": tokens.push(addToken(Comma)); advance(); continue;
                case ".": tokens.push(addToken(Dot)); advance(); continue;
                case "(": tokens.push(addToken(LParen)); advance(); continue;
                case ")": tokens.push(addToken(RParen)); advance(); continue;
                case "{": tokens.push(addToken(LBrace)); advance(); continue;
                case "}": tokens.push(addToken(RBrace)); advance(); continue;
                case "[": tokens.push(addToken(LBracket)); advance(); continue;
                case "]": tokens.push(addToken(RBracket)); advance(); continue;
                case "+":
                    var suffix = source.charAt(pos + 1);
                    if (source.charAt(pos + 1) == "=" || source.charAt(pos + 1) == "+") { advance(); tokens.push(addToken(Unknown("+" + suffix))); }
                    else tokens.push(addToken(Unknown("+")));
                    advance(); continue;
                case "-":
                    var suffix = source.charAt(pos + 1);
                    if (source.charAt(pos + 1) == "=" || source.charAt(pos + 1) == "-") { advance(); tokens.push(addToken(Unknown("-" + suffix))); }
                    else tokens.push(addToken(Unknown("-")));
                    advance(); continue;
                case "*":
                    var suffix = source.charAt(pos + 1);
                    if (source.charAt(pos + 1) == "=") { advance(); tokens.push(addToken(Unknown("*" + suffix))); }
                    else tokens.push(addToken(Unknown("*")));
                    advance(); continue;
                case "/":
                    var suffix = source.charAt(pos + 1);
                    if (source.charAt(pos + 1) == "=") { advance(); tokens.push(addToken(Unknown("/" + suffix))); }
                    else tokens.push(addToken(Unknown("/")));
                    advance(); continue;
                case "&":
                    if (source.charAt(pos + 1) == "&") {
                        advance();
                        tokens.push(addToken(Unknown("&&")));
                    } else {
                        tokens.push(addToken(Unknown("&")));
                    }
                    advance(); continue;
                case "|":
                    if (source.charAt(pos + 1) == "|") {
                        advance();
                        tokens.push(addToken(Unknown("||")));
                    } else {
                        tokens.push(addToken(Unknown("|")));
                    }
                    advance(); continue;
                case "^": tokens.push(addToken(Unknown("^"))); advance(); continue;
                case "\"":
                    tokens.push(readString());
                    continue;
            }

            if (isDigit(char)) {
                tokens.push(readNumber());
                continue;
            }

            if (isAlpha(char)) {
                tokens.push(readIdentifier());
                continue;
            }

            tokens.push(addToken(Unknown(char)));
            advance();
        }

        tokens.push(addToken(EOF));
        return tokens;
    }

    function advance() {
        pos++;
        col++;
    }

    function addToken(type:TokenType):Token {
        return new Token(type, line, col);
    }

    function isDigit(c:String):Bool return c >= "0" && c <= "9";
    function isAlpha(c:String):Bool return (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") || c == "_";
    function isAlphaNum(c:String):Bool return isAlpha(c) || isDigit(c);

    function readFormatted(tokens:Array<Token>):Void {
        var startLine = line;
        var startCol = col;
        advance(); advance();
        var literal = new StringBuf();
        function emit(t:TokenType):Void { tokens.push(new Token(t, line, col)); }
        function flush():Void {
            emit(Unknown("+")); emit(StringLiteral(literal.toString()));
            literal = new StringBuf();
        }
        emit(LParen); emit(StringLiteral(""));
        while (pos < source.length) {
            var ch = source.charAt(pos); advance();
            switch (ch) {
                case '"': flush(); emit(RParen); return;
                case "\n" | "\r": throw "Unterminated f-string at " + startLine + ":" + startCol;
                case "\\":
                    var e = source.charAt(pos); advance();
                    switch (e) {
                        case '"': literal.add('"');
                        case "\\": literal.add("\\");
                        case "n": literal.add("\n");
                        case "r": literal.add("\r");
                        case "t": literal.add("\t");
                        case "b": literal.addChar(8);
                        case "f": literal.addChar(12);
                        default: throw "Invalid f-string escape at " + line + ":" + col;
                    }
                case "{":
                    if (source.charAt(pos) == "{") { advance(); literal.add("{"); continue; }
                    flush();
                    var begin = pos; var beginCol = col; var depth = 1; var quoted = false;
                    while (pos < source.length && depth > 0) {
                        var x = source.charAt(pos);
                        if (x == "\n" || x == "\r") throw "Multiline f-string expression is not supported";
                        if (quoted && x == "\\") { advance(); if (pos < source.length) advance(); continue; }
                        if (x == '"') quoted = !quoted;
                        else if (!quoted && x == "{") depth++;
                        else if (!quoted && x == "}") { depth--; if (depth == 0) break; }
                        advance();
                    }
                    if (depth != 0) throw "Unclosed f-string expression at " + startLine + ":" + startCol;
                    var inner = source.substring(begin, pos);
                    if (inner.trim() == "") throw "Empty f-string expression at " + line + ":" + beginCol;
                    var nested = new Lexer(inner).scan();
                    nested.pop();
                    emit(Unknown("+")); emit(LParen);
                    for (t in nested) { t.line += line - 1; t.pos += beginCol - 1; tokens.push(t); }
                    emit(RParen); advance();
                case "}":
                    if (source.charAt(pos) != "}") throw "Unexpected } in f-string at " + line + ":" + col;
                    advance(); literal.add("}");
                default: literal.add(ch);
            }
        }
        throw "Unterminated f-string at " + startLine + ":" + startCol;
    }

    function readString():Token {
        var startCol = col;
        var startLine = line;
        advance();
        var b = new StringBuf();
        while (pos < source.length) {
            var c = source.charAt(pos); advance();
            if (c == '"') return new Token(StringLiteral(b.toString()), startLine, startCol);
            if (c == "\n" || c == "\r") throw "Unterminated string at " + startLine + ":" + startCol;
            if (c == "\\") {
                if (pos >= source.length) break;
                var e = source.charAt(pos); advance();
                switch(e) {
                    case '"': b.add('"');
                    case "\\": b.add("\\");
                    case "n": b.add("\n");
                    case "r": b.add("\r");
                    case "t": b.add("\t");
                    case "b": b.addChar(8);
                    case "f": b.addChar(12);
                    default: throw "Invalid string escape at " + line + ":" + col;
                }
            } else b.add(c);
        }
        throw "Unterminated string at " + startLine + ":" + startCol;
    }

    function readNumber():Token {
        var startCol = col;
        var start = pos;
        while (isDigit(source.charAt(pos))) advance();
        
        if (source.charAt(pos) == "." && isDigit(source.charAt(pos + 1))) {
            advance();
            while (isDigit(source.charAt(pos))) advance();
            return new Token(FloatLiteral(Std.parseFloat(source.substring(start, pos))), line, startCol);
        }
        
        return new Token(IntLiteral(Std.parseInt(source.substring(start, pos))), line, startCol);
    }

    function readIdentifier():Token {
        var startCol = col;
        var start = pos;
        while (isAlphaNum(source.charAt(pos))) advance();
        var val = source.substring(start, pos);
        var type = switch (val) {
            case "var": KwdVar;
            case "fn": KwdFn;
            case "struct": KwdStruct;
            case "class": KwdClass;
            case "extends": KwdExtends;
            case "ovr" | "override": KwdOverride;
            case "return": KwdReturn;
            case "pub": KwdPub;
            case "priv": KwdPriv;
            case "stat": KwdStat;
            case "static": KwdStat;
            case "if": KwdIf;
            case "else": KwdElse;
            case "while": KwdWhile;
            case "for": KwdFor;
            case "in": KwdIn;
            case "continue": KwdContinue;
            case "break": KwdBreak;
            case "true": BoolLiteral(true);
            case "false": BoolLiteral(false);
            case "this": KwdThis;
            case "new": KwdNew;
            case "enum": KwdEnum;
            case "int": TypeInt;
            case "float": TypeFloat;
            case "str": TypeStr;
            case "bool": TypeBool;
            case "void": TypeVoid;
            case "dyn": TypeDyn;
            case "import": KwdImport;
            case "extern": KwdExtern;
            case "native": KwdNative;
            case "and": KwdAnd;
            case "or": KwdOr;
            case "xor": KwdXor;
            default: Identifier(val);
        };

        return new Token(type, line, startCol);
    }
}
