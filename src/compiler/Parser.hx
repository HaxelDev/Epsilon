package compiler;

import compiler.Expr;
import compiler.Lexer.Token;
import compiler.Lexer.TokenType;

class Parser {
    var tokens:Array<Token>;
    var pos:Int = 0;

    var currentClass:String = null;
    var currentFunction:String = null;

    public var fileName:String;
    public var source:String;

    public function new(tokens:Array<Token>, source:String, ?fileName:String = "") {
        this.tokens = tokens;
        this.source = source;
        this.fileName = fileName;
    }

    public function parse():Array<Statement> {
        var ast = [];
        while (!isEOF()) {
            ast.push(parseStatement());
        }
        return ast;
    }

    function parseStatement():Statement {
        var startToken = peek();
        var stmt:Statement;
        stmt = switch (startToken.type) {
            case KwdVar: parseVarDecl(startToken);
            case KwdFn: parseFunction();
            case KwdStat: parseModifiers(startToken);
            case KwdPriv: parseModifiers(startToken);
            case KwdPub: parseModifiers(startToken);
            case KwdOverride: parseModifiers(startToken);
            case KwdClass: parseClass(startToken);
            case KwdReturn: parseReturn(startToken);
            case KwdIf: parseIf();
            case KwdWhile: parseWhile();
            case KwdThis: parseIdentifier(startToken);
            case LBrace: parseBlock();
            case Identifier(name): parseIdentifier(startToken);
            default:
                throw error('Unexpected token ${startToken.type}', startToken, startToken);
        }
        return stmt;
    }

    function parseModifiers(startToken:Token):Statement {
        var isPublic = true;
        var isStatic = false;
        var isPrivate = false;
        var isOverride = false;

        var modifiersChecked = true;
        while (modifiersChecked) {
            modifiersChecked = false;
            if (check(KwdPub)) {
                consume(KwdPub);
                isPublic = true;
                isPrivate = false;
                modifiersChecked = true;
            } else if (check(KwdPriv)) {
                consume(KwdPriv);
                isPrivate = true;
                isPublic = false;
                modifiersChecked = true;
            } else if (check(KwdStat)) {
                consume(KwdStat);
                isStatic = true;
                modifiersChecked = true;
            } else if (check(KwdOverride)) {
                consume(KwdOverride);
                isOverride = true;
                modifiersChecked = true;
            }
        }

        if (check(KwdFn)) {
            return parseFunction(startToken, isPublic, isStatic, isPrivate, isOverride);
        } else if (check(KwdVar)) {
            return parseVarDecl(startToken, isPublic, isStatic, isPrivate);
        } else {
            throw error('Expected function or var after modifiers', peek(), peek());
        }
    }

    function parseExpr():Expr {
        var left = parseComparison();

        while (checkAddOp()) {
            var opToken = consume(null);
            var opStr = switch(opToken.type) {
                case Unknown("+"): "+";
                case Unknown("-"): "-";
                default: "";
            }
            var right = parseComparison();
            left = EBinOp(left, opStr, right);
        }

        return left;
    }

    function parseTerm():Expr {
        var left = parsePrimary();

        while (checkMulOp()) {
            var opToken = consume(null);
            var opStr = switch(opToken.type) {
                case Unknown("*"): "*";
                case Unknown("/"): "/";
                default: "";
            }
            var right = parsePrimary();
            left = EBinOp(left, opStr, right);
        }

        return left;
    }

    function parseComparison():Expr {
        var left = parseTerm();

        while (checkCompOp()) {
            var opToken = consume(null);
            var opStr = switch(opToken.type) {
                case LAngle: "<";
                case RAngle: ">";
                case Unknown("<="): "<=";
                case Unknown(">="): ">=";
                case Unknown("=="): "==";
                case Unknown("!="): "!=";
                default: "";
            }
            var right = parseTerm();
            left = EBinOp(left, opStr, right);
        }

        return left;
    }

    function parsePrimary():Expr {
        var token = consume(null);
        var expr:Expr;
        switch (token.type) {
            case IntLiteral(v): expr = EInt(v);
            case FloatLiteral(v): expr = EFloat(v);
            case BoolLiteral(v): expr = EBool(v);
            case StringLiteral(v): expr = EString(v);
            case LBracket:
                var elements = [];
                if (!check(RBracket)) {
                    elements.push(parseExpr());
                    while (check(Comma)) {
                        consume(Comma);
                        elements.push(parseExpr());
                    }
                }
                consume(RBracket);
                expr = EArray(elements);
            case KwdThis:
                expr = EThis;
            case KwdNew:
                var classNameTok = consume(null);
                var className = switch (classNameTok.type) {
                    case Identifier(n): n;
                    default: throw error("Expected class name after 'new'", classNameTok, classNameTok);
                }
                consume(LParen);
                var args = [];
                if (!check(RParen)) {
                    args.push(parseExpr());
                    while (check(Comma)) {
                        consume(Comma);
                        args.push(parseExpr());
                    }
                }
                consume(RParen);
                expr = ENew(className, args);
            case Identifier(name):
                expr = EIdentifier(name);
            default:
                throw error("Expected expression value", token);
        }

        while (check(Dot) || check(LBracket)) {
            if (check(Dot)) {
                consume(Dot);
                var memberToken = consume(null);
                var member = switch (memberToken.type) {
                    case Identifier(m): m;
                    default: throw error("Expected member name after '.'", memberToken, memberToken);
                }
                expr = EMemberAccess(expr, member);
            } else if (check(LBracket)) {
                consume(LBracket);
                var index = parseExpr();
                consume(RBracket);
                expr = EArrayAccess(expr, index);
            }
        }

        if (check(LParen)) {
            consume(LParen);
            var args = [];
            if (!check(RParen)) {
                args.push(parseExpr());
                while (check(Comma)) {
                    consume(Comma);
                    args.push(parseExpr());
                }
            }
            consume(RParen);
            expr = ECall(expr, args);
        }

        return expr;
    }

    function parseVarDecl(startToken:Token, ?isPublic:Bool = true, ?isStatic:Bool = false, ?isPrivate:Bool = false, ?isOverride:Bool = false):Statement {
        if (startToken == null) {
            var modifiersChecked = true;
            while (modifiersChecked) {
                modifiersChecked = false;
                if (check(KwdPub)) {
                    consume(KwdPub);
                    isPublic = true;
                    isPrivate = false;
                    modifiersChecked = true;
                } else if (check(KwdPriv)) {
                    consume(KwdPriv);
                    isPrivate = true;
                    isPublic = false;
                    modifiersChecked = true;
                } else if (check(KwdStat)) {
                    consume(KwdStat);
                    isStatic = true;
                    modifiersChecked = true;
                } else if (check(KwdOverride)) {
                    consume(KwdOverride);
                    isOverride = true;
                    modifiersChecked = true;
                }
            }
        }

        consume(KwdVar);

        var nameTok = consume(null);
        var name = switch (nameTok.type) {
            case Identifier(n): n;
            default: throw error("Expected variable name", nameTok, nameTok);
        }

        var type:String = null;
        if (check(Colon)) {
            consume(Colon);
            type = parseType();
        }

        var value:Expr = null;
        var lastToken:Token = null;

        if (check(Assign)) {
            consume(Assign);
            value = parseExpr();
            lastToken = tokens[pos - 1];
        } else if (currentClass == null) {
            throw error("Expected '=' after variable name/type", peek(), peek());
        }

        if (!check(Semicolon))
            throw error("Expected ';' after variable declaration", lastToken != null ? lastToken : tokens[pos - 1], lastToken != null ? lastToken : tokens[pos - 1]);
        consume(Semicolon);

        return SVarDecl(name, type, value, isPublic, isStatic, isPrivate);
    }

    function parseFunction(?startToken:Token, ?isPublic:Bool = true, ?isStatic:Bool = false, ?isPrivate:Bool = false, ?isOverride:Bool = false):Statement {
        if (startToken == null) {
            isPublic = true;
            isStatic = false;
            isPrivate = false;
            isOverride = false;
            if (check(KwdPub) || check(KwdPriv) || check(KwdStat) || check(KwdOverride)) {
                var modifiersChecked = true;
                while (modifiersChecked) {
                    modifiersChecked = false;
                    if (check(KwdPub)) {
                        consume(KwdPub);
                        isPublic = true;
                        isPrivate = false;
                        modifiersChecked = true;
                    } else if (check(KwdPriv)) {
                        consume(KwdPriv);
                        isPrivate = true;
                        isPublic = false;
                        modifiersChecked = true;
                    } else if (check(KwdStat)) {
                        consume(KwdStat);
                        isStatic = true;
                        modifiersChecked = true;
                    } else if (check(KwdOverride)) {
                        consume(KwdOverride);
                        isOverride = true;
                        modifiersChecked = true;
                    }
                }
            }
        }
        consume(KwdFn);

        var nameTok = consume(null);
        var funcName = switch(nameTok.type) {
            case Identifier(n): n;
            case KwdNew: "new";
            default: throw error("Expected function name", nameTok);
        }

        var prevFunc = currentFunction;
        currentFunction = funcName;

        var typeParams:Array<String> = [];
        if (check(LAngle)) {
            consume(LAngle);
            var tpTok = consume(null);
            typeParams.push(tokenString(tpTok));
            while (check(Comma)) {
                consume(Comma);
                tpTok = consume(null);
                typeParams.push(tokenString(tpTok));
            }
            consume(RAngle);
        }

        consume(LParen);
        var params = [];
        if (!check(RParen)) {
            params.push(parseParam());
            while (check(Comma)) {
                consume(Comma);
                params.push(parseParam());
            }
        }
        consume(RParen);

        var retType = "void";
        if (check(Colon)) {
            consume(Colon);
            retType = parseType();
        }

        consume(LBrace);
        var body = [];
        while (!check(RBrace) && !isEOF()) {
            body.push(parseStatement());
        }

        if (isEOF())
            throw error("Unexpected EOF in function body", peek());

        consume(RBrace);

        currentFunction = prevFunc;
        return SFunction(funcName, params, retType, body, isPublic, isStatic, isPrivate, isOverride, typeParams);
    }

    function parseParam():{name:String, type:String} {
        var nameTok = consume(null);
        var name = switch (nameTok.type) {
            case Identifier(n): n;
            default: throw error("Expected parameter name", nameTok);
        }
        consume(Colon);
        var type = parseType();
        return {name: name, type: type};
    }

    function parseClass(startToken:Token):Statement {
        consume(KwdClass);

        var nameTok = consume(null);
        var className = switch (nameTok.type) {
            case Identifier(n): n;
            default: throw error("Expected class name", nameTok);
        }

        var typeParams:Array<String> = [];
        if (check(LAngle)) {
            consume(LAngle);
            var tpTok = consume(null);
            typeParams.push(tokenString(tpTok));
            while (check(Comma)) {
                consume(Comma);
                tpTok = consume(null);
                typeParams.push(tokenString(tpTok));
            }
            consume(RAngle);
        }

        var parent:String = null;
        if (check(KwdExtends)) {
            consume(KwdExtends);
            var parentTok = consume(null);
            parent = switch (parentTok.type) {
                case Identifier(n): n;
                default: throw error("Expected parent class name", parentTok);
            }
        }

        var prevClass = currentClass;
        currentClass = className;

        consume(LBrace);

        var body = [];
        while (!check(RBrace) && !isEOF()) {
            body.push(parseStatement());
        }

        if (isEOF())
            throw error("Unexpected EOF in class body", peek());

        consume(RBrace);

        currentClass = prevClass;
        return SClass(className, parent, body, typeParams);
    }

    function parseIdentifier(startToken:Token):Statement {
        var firstToken = startToken;
        var nameTok = consume(null);
        var name = tokenString(nameTok);

        var expr:Expr = switch (startToken.type) {
            case KwdThis: EThis;
            default: EIdentifier(name);
        };

        while (check(Dot) || check(LBracket)) {
            if (check(Dot)) {
                consume(Dot);
                var memberTok = consume(null);
                expr = EMemberAccess(expr, tokenString(memberTok));
            } else if (check(LBracket)) {
                consume(LBracket);
                var index = parseExpr();
                consume(RBracket);
                expr = EArrayAccess(expr, index);
            }
        }

        if (check(Assign)) {
            consume(Assign);
            var value = parseExpr();
            if (!check(Semicolon)) {
                throw error("Expected ';' after assignment", firstToken, tokens[pos - 1]);
            }
            consume(Semicolon);
            return SAssignExpr(expr, value);
        } else {
            consume(LParen);
            var args = [];
            if (!check(RParen)) {
                args.push(parseExpr());
                while (check(Comma)) {
                    consume(Comma);
                    args.push(parseExpr());
                }
            }
            consume(RParen);

            var lastToken = tokens[pos - 1];

            if (!check(Semicolon)) {
                throw error("Expected ';' after function call", firstToken, lastToken);
            }
            consume(Semicolon);
            return SCall(expr, args);
        }
    }

    function parseCallExpr():Expr {
        var expr = parsePrimary();
        if (check(LParen)) {
            consume(LParen);
            var args:Array<Expr> = [];
            if (!check(RParen)) {
                args.push(parseExpr());
                while (check(Comma)) {
                    consume(Comma);
                    args.push(parseExpr());
                }
            }
            consume(RParen);
            return ECall(expr, args);
        } else {
            return expr;
        }
    }

    function parseReturn(startToken:Token):Statement {
        consume(KwdReturn);

        var expr:Expr = null;
        var lastToken:Token = tokens[pos - 1];
        if (!check(Semicolon)) {
            expr = parseExpr();
            lastToken = tokens[pos - 1];
        }

        if (!check(Semicolon)) {
            throw error("Expected ';' after return statement", lastToken, lastToken);
        }
        consume(Semicolon);
        return SReturn(expr);
    }

    function parseIf():Statement {
        consume(KwdIf);
        consume(LParen);
        var condition = parseExpr();
        consume(RParen);
        var thenBranch = parseStatement();
        var elseBranch:Statement = null;
        if (check(KwdElse)) {
            consume(KwdElse);
            if (check(KwdIf)) {
                elseBranch = parseIf();
            } else {
                elseBranch = parseStatement();
            }
        }
        return SIf(condition, thenBranch, elseBranch);
    }

    function parseWhile():Statement {
        consume(KwdWhile);
        consume(LParen);
        var condition = parseExpr();
        consume(RParen);
        var body = parseStatement();
        return SWhile(condition, body);
    }

    function parseBlock():Statement {
        consume(LBrace);
        var stmts = [];
        while (!check(RBrace) && !isEOF()) {
            stmts.push(parseStatement());
        }
        consume(RBrace);
        return SBlock(stmts);
    }

    function peek():Token return tokens[pos];

    function consume(expected:TokenType):Token {
        if (isEOF())
            throw error("Unexpected end of file (EOF)", peek());
        var token = tokens[pos];
        if (expected != null &&
            Type.enumIndex(token.type) != Type.enumIndex(expected)) {
            throw error(
                'Expected $expected but found ${token.type}',
                token
            );
        }
        pos++;
        return token;
    }

    function error(msg:String, ?startToken:Lexer.Token, ?endToken:Lexer.Token):CompilerError {
        var line = startToken != null ? startToken.line : -1;
        var colStart  = startToken != null ? startToken.pos : -1;
        var colEnd = endToken != null ? endToken.pos + tokenString(endToken).length : colStart;

        var symbolText = "";
        if (startToken != null && endToken != null && source != "") {
            symbolText = source.substring(colStart, colEnd);
        }

        var err = new CompilerError(
            msg,
            fileName,
            line,
            colStart,
            currentClass,
            currentFunction,
            symbolText,
            source
        );
        err.report();
        return null;
    }

    function tokenString(token:Lexer.Token):String {
        switch(token.type) {
            case Identifier(n): return n;
            case IntLiteral(v): return Std.string(v);
            case FloatLiteral(v): return Std.string(v);
            case BoolLiteral(v): return v ? "true" : "false";
            case KwdTrue: return "true";
            case KwdFalse: return "false";
            case StringLiteral(s): return '"' + s + '"';
            default: return "";
        }
    }

    function lastTokenEnd():Int {
        if (pos == 0) return 0;
        var t = tokens[pos - 1];
        return t.pos + tokenString(t).length;
    }

    function check(type:TokenType):Bool {
        if (isEOF()) return false;
        return Type.enumIndex(peek().type) == Type.enumIndex(type);
    }

    function checkNext(type:TokenType):Bool {
        if (pos + 1 >= tokens.length) return false;
        return Type.enumIndex(tokens[pos + 1].type) == Type.enumIndex(type);
    }

    function checkOp():Bool {
        if (isEOF()) return false;
        var t = peek().type;
        return switch(t) {
            case Unknown("+") | Unknown("-"): true;
            default: false;
        }
    }

    function checkAddOp():Bool {
        if (isEOF()) return false;
        var t = peek().type;
        return switch(t) {
            case Unknown("+") | Unknown("-"): true;
            default: false;
        }
    }

    function checkCompOp():Bool {
        if (isEOF()) return false;
        var t = peek().type;
        return switch(t) {
            case LAngle | RAngle | Unknown("<=") | Unknown(">=") | Unknown("==") | Unknown("!="): true;
            default: false;
        }
    }

    function checkMulOp():Bool {
        if (isEOF()) return false;
        var t = peek().type;
        return switch(t) {
            case Unknown("*") | Unknown("/"): true;
            default: false;
        }
    }

    function isEOF():Bool return Type.enumIndex(peek().type) == Type.enumIndex(EOF);

    function parseType():String {
        var token = consume(null);
        switch (token.type) {
            case TypeInt: return "int";
            case TypeFloat: return "float";
            case TypeStr: return "str";
            case TypeBool: return "bool";
            case TypeVoid: return "void";
            case TypeDyn: return "dyn";
            case TypeArray:
                consume(LAngle);
                var elementType = parseType();
                consume(RAngle);
                return "array<" + elementType + ">";
            case Identifier(t):
                if (check(LAngle)) {
                    consume(LAngle);
                    var inner = parseType();
                    while (check(Comma)) {
                        consume(Comma);
                        inner += "," + parseType();
                    }
                    consume(RAngle);
                    return t + "<" + inner + ">";
                } else {
                    return t;
                }
            default: throw error("Expected type", token);
        }
    }
}
