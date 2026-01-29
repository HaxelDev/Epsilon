package compiler;

import compiler.Expr;
import compiler.Lexer.Token;
import compiler.Lexer.TokenType;

class Parser {
    var tokens:Array<Token>;
    var pos:Int = 0;

    var currentClass:String = null;
    var currentFunction:String = null;

    var fileName:String = "source.epsilon";

    public function new(tokens:Array<Token>) {
        this.tokens = tokens;
    }

    public function parse():Array<Statement> {
        var ast = [];
        while (!isEOF()) {
            ast.push(parseStatement());
        }
        return ast;
    }

    function parseStatement():Statement {
        var token = peek();

        return switch (token.type) {
            case KwdLet: 
                parseVarDecl();
            case KwdFunction:
                parseFunction();
            case KwdClass:
                parseClass();
            case KwdReturn:
                parseReturn();
            case Identifier(name):
                if (checkNext(LParen))
                    parseCall();
                else
                    throw error('Unexpected identifier "$name"', token);
            default:
                throw error('Unexpected token ${token.type}', token);
        }
    }

    function parseExpr():Expr {
        var left = parsePrimary();

        while (checkOp()) {
            var opToken = consume(null);
            var opStr = switch(opToken.type) {
                case Unknown("+"): "+";
                case Unknown("-"): "-";
                default: "";
            }
            var right = parsePrimary();
            left = EBinOp(left, opStr, right);
        }

        return left;
    }

    function parsePrimary():Expr {
        var token = consume(null);
        switch (token.type) {
            case IntLiteral(v): return EInt(v);
            case StringLiteral(v): return EString(v);
            case Identifier(name): return EIdentifier(name);
            default:
                throw error("Expected expression value", token);
        }
    }

    function parseVarDecl():Statement {
        consume(KwdLet);

        var nameTok = consume(null);
        var name = switch (nameTok.type) {
            case Identifier(n): n;
            default: throw error("Expected variable name", nameTok);
        }

        var type:String = null;
        if (check(Colon)) {
            consume(Colon);
            var typeTok = consume(null);
            type = switch (typeTok.type) {
                case Identifier(t): t;
                default: throw error("Expected variable type", typeTok);
            }
        }

        if (!check(Assign))
            throw error("Expected '=' after variable name/type", peek());
        consume(Assign);

        var value:Expr;

        if (check(Identifier("")) && checkNext(LParen)) {
            value = parseCallExpr();
        } else {
            value = parseExpr();
        }

        if (!check(Semicolon))
            throw error("Expected ';' after variable declaration", peek());
        consume(Semicolon);

        return SVarDecl(name, type, value);
    }

    function parseFunction():Statement {
        consume(KwdFunction);
        
        var nameTok = consume(null);
        var funcName = switch(nameTok.type) {
            case Identifier(n): n;
            default: throw error("Expected function name", nameTok);
        }

        var prevFunc = currentFunction;
        currentFunction = funcName;

        consume(LParen);
        consume(RParen);
        
        var retType = "Void";
        if (check(Colon)) {
            consume(Colon);
            retType = switch(consume(null).type) {
                case Identifier(t): t;
                default: throw error("Expected return type", peek());
            }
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
        return SFunction(funcName, [], retType, body);
    }

    function parseClass():Statement {
        consume(KwdClass);

        var nameTok = consume(null);
        var className = switch (nameTok.type) {
            case Identifier(n): n;
            default: throw error("Expected class name", nameTok);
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
        return SClass(className, body);
    }

    function parseCall():Statement {
        var name = switch(consume(null).type) {
            case Identifier(n): n;
            default: "";
        }
        consume(LParen);
        var args = [];
        if (!check(RParen)) {
            args.push(parseExpr());
        }
        consume(RParen);
        consume(Semicolon);
        return SCall(name, args);
    }

    function parseCallExpr():Expr {
        var name = switch (consume(null).type) {
            case Identifier(n): n;
            default: throw error("Expected function name", peek());
        }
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
        return ECall(name, args);
    }

    function parseReturn():Statement {
        consume(KwdReturn);

        var expr:Expr = null;
        if (!check(Semicolon)) {
            expr = parseExpr();
        }

        consume(Semicolon);
        return SReturn(expr);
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

    function error(msg:String, ?token:compiler.Lexer.Token):CompilerError {
        var line = token != null ? token.line : -1;
        var col = token != null ? token.pos : -1;
        var err = new CompilerError(
            msg,
            fileName,
            line,
            col,
            currentClass,
            currentFunction
        );
        err.report();
        return null;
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

    function isEOF():Bool return Type.enumIndex(peek().type) == Type.enumIndex(EOF);
}
