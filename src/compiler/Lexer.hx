package compiler;

using StringTools;

enum TokenType {
    KwdLet;         // let
    KwdFunction;    // function
    KwdClass;       // class
    KwdReturn;      // return

    Identifier(name:String); // x, variable, String, Void
    IntLiteral(value:Int);   // 123
    FloatLiteral(value:Float); // 3.14
    StringLiteral(value:String); // "text"

    Assign;         // =
    Colon;          // :
    Semicolon;      // ;
    Comma;          // ,
    Dot;            // .
    LParen;         // (
    RParen;         // )
    LBrace;         // {
    RBrace;         // }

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

            switch (char) {
                case "=": tokens.push(addToken(Assign)); advance(); continue;
                case ":": tokens.push(addToken(Colon)); advance(); continue;
                case ";": tokens.push(addToken(Semicolon)); advance(); continue;
                case ",": tokens.push(addToken(Comma)); advance(); continue;
                case "(": tokens.push(addToken(LParen)); advance(); continue;
                case ")": tokens.push(addToken(RParen)); advance(); continue;
                case "{": tokens.push(addToken(LBrace)); advance(); continue;
                case "}": tokens.push(addToken(RBrace)); advance(); continue;
                case "+": tokens.push(addToken(Unknown("+"))); advance(); continue;
                case "-": tokens.push(addToken(Unknown("-"))); advance(); continue;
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

    function readString():Token {
        var startCol = col;
        advance();
        var start = pos;
        while (pos < source.length && source.charAt(pos) != "\"") advance();
        var val = source.substring(start, pos);
        advance();
        return new Token(StringLiteral(val), line, startCol);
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
            case "let": KwdLet;
            case "function": KwdFunction;
            case "class": KwdClass;
            case "return": KwdReturn;
            default: Identifier(val);
        };

        return new Token(type, line, startCol);
    }
}
