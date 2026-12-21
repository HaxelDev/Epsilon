package compiler;

import compiler.Expr;
import compiler.Lexer.Token;
import compiler.Lexer.TokenType;

class Parser {
    var tokens:Array<Token>;
    var pos:Int = 0;

    var currentClass:String = null;
    var currentFunction:String = null;
    var isCurrentClassExtern:Bool = false;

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
            parseRecovering(ast, false);
        }
        return ast;
    }

    // Recover at a statement boundary, respecting nested blocks and parentheses.
    function parseRecovering(target:Array<Statement>, insideBlock:Bool):Void {
        var start = pos;
        var savedClass = currentClass;
        var savedFunction = currentFunction;
        var savedExtern = isCurrentClassExtern;
        try {
            target.push(parseStatement());
        } catch (e:CompilerError) {
            currentClass = savedClass;
            currentFunction = savedFunction;
            isCurrentClassExtern = savedExtern;
            pos = start;
            var braces = 0;
            var parens = 0;
            while (!isEOF()) {
                if (check(RBrace) && braces == 0 && insideBlock) break;
                if (check(LBrace)) braces++;
                if (check(LParen)) parens++;
                if (check(RParen) && parens > 0) parens--;
                if (check(RBrace) && braces > 0) {
                    braces--;
                    pos++;
                    if (braces == 0 && parens == 0 && !check(KwdElse)) break;
                    continue;
                }
                var boundary = check(Semicolon) && braces == 0 && parens == 0;
                pos++;
                if (boundary) break;
            }
            if (pos == start && !isEOF() && !(insideBlock && check(RBrace))) pos++;
        }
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
            case KwdClass: parseClass(startToken, false);
            case KwdStruct: parseStruct();
            case KwdImport: parseImport();
            case KwdExtern: 
                consume(KwdExtern);
                if (check(KwdClass)) {
                    consume(KwdClass);
                    parseClass(startToken, true);
                } else {
                    throw error("Expected 'class' after 'extern'", peek());
                }
            case KwdReturn: parseReturn(startToken);
            case KwdContinue: parseContinue();
            case KwdBreak: parseBreak();
            case KwdIf: parseIf();
            case KwdWhile: parseWhile();
            case KwdFor: parseFor();
            case KwdThis: parseIdentifier(startToken);
            case Unknown("++") | Unknown("--"): parseIdentifier(startToken);
            case LBrace: parseBlock();
            case Identifier(name): parseIdentifier(startToken);
            default:
                throw error('Unexpected token ${startToken.type}', startToken, startToken);
        }
        DebugSource.record(stmt, fileName, startToken.line);
        return stmt;
    }

    function parseModifiers(startToken:Token):Statement {
        var isPublic = true;
        var isStatic = false;
        var isPrivate = false;
        var isOverride = false;
        var isExtern = false;
        isExtern = isExtern || isCurrentClassExtern;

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
            } else if (check(KwdExtern)) {
                consume(KwdExtern);
                isExtern = true;
                modifiersChecked = true;
            }
        }

        if (check(KwdFn)) {
            return parseFunction(startToken, isPublic, isStatic, isPrivate, isOverride, isExtern);
        } else if (check(KwdVar)) {
            return parseVarDecl(startToken, isPublic, isStatic, isPrivate);
        } else {
            throw error('Expected function or var after modifiers', peek(), peek());
        }
    }

    function parseExpr():Expr {
        var left = parseComparison();

        while (checkLogicalOp()) {
            var opToken = consume(null);
            var opStr = switch(opToken.type) {
                case Unknown("&&"): "and";
                case Unknown("||"): "or";
                case Unknown("^"): "xor";
                case KwdAnd: "and";
                case KwdOr: "or";
                case KwdXor: "xor";
                default: "";
            }
            var right = parseComparison();
            left = EBinOp(left, opStr, right);
        }

        return left;
    }

    function parseComparison():Expr {
        var left = parseAdditive();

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
            var right = parseAdditive();
            left = EBinOp(left, opStr, right);
        }

        return left;
    }

    function parseAdditive():Expr {
        var left = parseTerm();

        while (checkAddOp()) {
            var opToken = consume(null);
            var opStr = switch(opToken.type) {
                case Unknown("+"): "+";
                case Unknown("-"): "-";
                default: "";
            }
            var right = parseTerm();
            left = EBinOp(left, opStr, right);
        }

        return left;
    }

    function parseTerm():Expr {
        var left = parseUnary();

        while (checkMulOp()) {
            var opToken = consume(null);
            var opStr = switch(opToken.type) {
                case Unknown("*"): "*";
                case Unknown("/"): "/";
                case Unknown("%"): "%";
                default: "";
            }
            var right = parseUnary();
            left = EBinOp(left, opStr, right);
        }

        return left;
    }

    function parseUnary():Expr {
        if (isEOF()) {
            return parsePrimary();
        }

        switch (peek().type) {
            case Unknown("++") | Unknown("--"):
                var op = consume(null).type;
                return EUpdate(parseUnary(), Type.enumEq(op, Unknown("++")) ? 1 : -1, true);
            case Unknown("!"):
                consume(null);
                return EBinOp(parseUnary(), "==", EBool(false));
            case Unknown("-"):
                consume(null);
                var operand = parseUnary();
                return switch (operand) {
                    case EInt(v): EInt(-v);
                    case EFloat(v): EFloat(-v);
                    default: EBinOp(EInt(0), "-", operand);
                };
            case Unknown("+"):
                consume(null);
                return parseUnary();
            default:
                return parsePrimary();
        }
    }

    function parsePrimary():Expr {
        var expr:Expr;
        var token = peek();
        if (check(LParen)) {
            consume(LParen);
            expr = parseExpr();
            consume(RParen);
        } else {
            token = consume(null);
            switch (token.type) {
                case KwdFn:
                    consume(LParen);
                    var params:Array<Parameter> = [];
                    if (!check(RParen)) { params.push(parseParam()); while (check(Comma)) { consume(Comma); params.push(parseParam()); } }
                    consume(RParen); consume(Colon); var ret = parseType();
                    consume(LBrace); var body:Array<Statement> = [];
                    while (!check(RBrace) && !isEOF()) parseRecovering(body, true);
                    consume(RBrace); expr = ELambda(params, ret, body);
                case IntLiteral(v): expr = EInt(v);
                case FloatLiteral(v): expr = EFloat(v);
                case BoolLiteral(v): expr = EBool(v);
                case StringLiteral(v): expr = EString(v);
                case LBrace:
                    var keys:Array<Expr> = [];
                    var values:Array<Expr> = [];
                    while (!check(RBrace)) {
                        keys.push(parseExpr()); consume(Colon); values.push(parseExpr());
                        if (!check(Comma)) break;
                        consume(Comma);
                    }
                    consume(RBrace); expr = EMap(keys, values);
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
        }

        while (true) {
            if (check(Dot)) {
                consume(Dot);
                var memberToken = consume(null);
                var member = switch (memberToken.type) {
                    case Identifier(m): m;
                    default: throw error("Expected member name after '.'", memberToken, memberToken);
                }
                expr = EMemberAccess(expr, member, {
                    file: fileName,
                    source: source,
                    line: memberToken.line,
                    column: memberToken.pos
                });
            } else if (check(LBracket)) {
                consume(LBracket);
                var index = parseExpr();
                consume(RBracket);
                expr = EArrayAccess(expr, index);
            } else {
                expr = typedJsonMember(expr);
                if (!check(LParen)) break;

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
        }

        switch (peek().type) {
            case Unknown("++"): consume(null); expr = EUpdate(expr, 1, false);
            case Unknown("--"): consume(null); expr = EUpdate(expr, -1, false);
            default:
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

    function parseFunction(?startToken:Token, ?isPublic:Bool = true, ?isStatic:Bool = false, ?isPrivate:Bool = false, ?isOverride:Bool = false, ?isExtern:Bool = false):Statement {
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
        
        // If we're in an extern class and isExtern wasn't explicitly set, inherit from isCurrentClassExtern
        if (isCurrentClassExtern && !isExtern) {
            isExtern = true;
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

        if (isExtern) {
            var nativeName:String = null;
            if (check(KwdNative)) {
                consume(KwdNative);
                var nativeTok = consume(null);
                nativeName = switch (nativeTok.type) {
                    case StringLiteral(s): s;
                    default: throw error("Expected string literal for native name", nativeTok);
                }
            } else if (check(Assign)) {
                consume(Assign);
                var nameToken = consume(null);
                nativeName = switch (nameToken.type) {
                    case StringLiteral(s): s;
                    default: throw error("Expected native symbol string for extern function", nameToken, nameToken);
                }
            } else {
                nativeName = funcName;
            }

            if (!check(Semicolon)) {
                throw error("Expected ';' after extern function declaration", peek(), peek());
            }
            consume(Semicolon);
            currentFunction = prevFunc;
            return SFunction(funcName, params, retType, [], isPublic, isStatic, isPrivate, isOverride, typeParams, true, nativeName);
        }

        consume(LBrace);
        var body = [];
        while (!check(RBrace) && !isEOF()) {
            parseRecovering(body, true);
        }

        if (isEOF())
            throw error("Unexpected EOF in function body", peek());

        consume(RBrace);

        currentFunction = prevFunc;
        return SFunction(funcName, params, retType, body, isPublic, isStatic, isPrivate, isOverride, typeParams, false, null);
    }

    function parseParam():Parameter {
        var nameTok = consume(null);
        var name = switch (nameTok.type) {
            case Identifier(n): n;
            default: throw error("Expected parameter name", nameTok);
        }
        consume(Colon);
        var type = parseType();
        var value:Expr = null;
        if (check(Assign)) { consume(Assign); value = parseExpr(); }
        return {name: name, type: type, defaultValue:value};
    }

    function typedJsonMember(expr:Expr):Expr {
        if (!check(LAngle)) return expr;
        switch(expr) {
            case EMemberAccess(EIdentifier("Json"), member, position) if (member == "load" || member == "parse"):
                consume(LAngle); var t = parseType(); consume(RAngle);
                return EMemberAccess(EIdentifier("Json"), member + "<" + t + ">", position);
            default: return expr;
        }
    }

    function literalDefault(e:Expr):Dynamic {
        return switch(e) {
            case EInt(v): v;
            case EFloat(v): v;
            case EString(v): v;
            case EBool(v): v;
            case EArray(items): [for (item in items) literalDefault(item)];
            default: throw error("Struct defaults must be literals or arrays of literals", peek());
        };
    }

    function parseStruct():Statement {
        consume(KwdStruct);
        var name = switch(consume(null).type) { case Identifier(n): n; default: throw error("Expected struct name", peek()); };
        consume(LBrace);
        var body:Array<Statement> = [];
        var fields:Array<Dynamic> = [];
        var seen = new Map<String,Bool>();
        while (!check(RBrace) && !isEOF()) {
            var field = switch(consume(null).type) { case Identifier(n): n; default: throw error("Expected struct field", peek()); };
            if (seen.exists(field) || StringTools.startsWith(field,"__")) throw error("Duplicate or reserved struct field: " + field, peek());
            seen.set(field,true);
            consume(Colon); var t = parseType();
            var value:Expr = null;
            if (check(Assign)) { consume(Assign); value = parseExpr(); }
            consume(Semicolon);
            fields.push({name:field, type:t, optional:value != null, value:value == null ? null : literalDefault(value)});
            body.push(SVarDecl(field,t,value,true,false,false));
        }
        consume(RBrace);
        body.push(SVarDecl("__struct_schema","str",EString(haxe.Json.stringify(fields)),false,true,true));
        return SClass(name,null,body,[]);
    }

    function parseClass(startToken:Token, isExtern:Bool = false):Statement {
        if (!isExtern) consume(KwdClass);

        var nameTok = consume(null);
        var className = switch (nameTok.type) {
            case Identifier(n): n;
            default: throw error("Expected class name", nameTok);
        }

        var prevExtern = isCurrentClassExtern;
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
        // Legacy extern classes start with @include; otherwise inject Epsilon members.
        var nativeExtern = isExtern && check(LBrace) && checkNext(At);
        isCurrentClassExtern = nativeExtern;
        if (isExtern && !nativeExtern) {
            if (parent != null || typeParams.length != 0)
                throw error("Injection cannot declare inheritance or type parameters", startToken);
            consume(LBrace);
            var injected:Array<Statement> = [];
            while (!check(RBrace) && !isEOF()) {
                parseRecovering(injected, true);
            }
            consume(RBrace);
            currentClass = prevClass;
            isCurrentClassExtern = prevExtern;
            return SClassInjection(className, injected);
        }

        if (nativeExtern) {
            var include:String = null;
            consume(LBrace);
            var body = [];
            while (!check(RBrace) && !isEOF()) {
                if (check(At)) {
                    consume(At);
                    var identTok = consume(null);
                    var identName = switch (identTok.type) {
                        case Identifier(name): name;
                        default: throw error("Expected identifier after @", identTok);
                    }
                    if (identName == "include") {
                        consume(LParen);
                        var includeTok = consume(null);
                        include = switch (includeTok.type) {
                            case StringLiteral(s): s;
                            default: throw error("Expected string literal for include", includeTok);
                        }
                        consume(RParen);
                    } else {
                        throw error("Unknown extern class annotation @" + identName, identTok);
                    }
                } else {
                    parseRecovering(body, true);
                }
            }
            consume(RBrace);
            currentClass = prevClass;
            isCurrentClassExtern = prevExtern;
            if (include == null) {
                throw error("Extern class must have @:include annotation", startToken);
            }
            return SExternClass(className, include, body);
        }

        consume(LBrace);

        var body = [];
        while (!check(RBrace) && !isEOF()) {
            parseRecovering(body, true);
        }

        if (isEOF())
            throw error("Unexpected EOF in class body", peek());

        consume(RBrace);

        currentClass = prevClass;
        isCurrentClassExtern = prevExtern;
        return SClass(className, parent, body, typeParams);
    }

    function parseImport():Statement {
        consume(KwdImport);

        var parts = [];
        var token = consume(null);
        var name = switch (token.type) {
            case Identifier(n): n;
            default: throw error("Expected import path", token, token);
        }
        parts.push(name);

        while (check(Dot)) {
            consume(Dot);
            token = consume(null);
            var part = switch (token.type) {
                case Identifier(n): n;
                default: throw error("Expected identifier in import path", token, token);
            }
            parts.push(part);
        }

        if (!check(Semicolon)) {
            throw error("Expected ';' after import statement", token, token);
        }
        consume(Semicolon);

        return SImport(parts.join("."));
    }

    function parseIdentifier(startToken:Token):Statement {
        var stmt = parseForAssignment();
        consume(Semicolon);
        return stmt;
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

        if (check(Semicolon)) {
            consume(Semicolon);
        }
        return SReturn(expr);
    }

    function parseContinue():Statement {
        consume(KwdContinue);
        if (!check(Semicolon)) {
            throw error("Expected ';' after continue", peek(), peek());
        }
        consume(Semicolon);
        return SContinue;
    }

    function parseBreak():Statement {
        consume(KwdBreak);
        if (!check(Semicolon)) {
            throw error("Expected ';' after break", peek(), peek());
        }
        consume(Semicolon);
        return SBreak;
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


    function parseFor():Statement {
        consume(KwdFor);
        consume(LParen);

        if (check(KwdVar)) {
            consume(KwdVar);

            var varNameTok = consume(null);

            var varName = switch (varNameTok.type) {
                case Identifier(n): n;
                default: throw error("Expected variable name after 'var' in for-in", varNameTok);
            }

            if (check(KwdIn)) {
                consume(KwdIn);
                var arrayExpr = parseExpr();
                consume(RParen);
                var body = parseStatement();
                return SForIn(varName, arrayExpr, body);
            }
    
            var type:String = null;
            if (check(Colon)) {
                consume(Colon);
                type = parseType();
            }

            var value:Expr = null;
            if (check(Assign)) {
                consume(Assign);
                value = parseExpr();
            }

            var init:Statement = SVarDecl(
                varName,
                type,
                value,
                true,
                false,
                false
            );
            consume(Semicolon);
    
            var condition:Expr = null;
            if (!check(Semicolon)) {
                condition = parseExpr();
            }
            consume(Semicolon);

            var update:Statement = null;
            if (!check(RParen)) {
                update = parseForAssignment();
            }

            consume(RParen);
            var body = parseStatement();
            return SFor(init, condition, update, body);
        }

        if (isIdentifier() && checkNext(KwdIn)) {
            var nameTok = consume(null);
            var varName = switch (nameTok.type) {
                case Identifier(n): n;
                default: throw error("Expected variable name", nameTok);
            }
            consume(KwdIn);
            var arrayExpr = parseExpr();
            consume(RParen);
            var body = parseStatement();
            return SForIn(varName, arrayExpr, body);
        }

        var init:Statement = null;
        if (!check(Semicolon)) {
            if (check(KwdVar)) {
                init = parseVarDecl(null);
            } else {
                init = parseForAssignment();
            }
        }

        consume(Semicolon);

        var condition:Expr = null;
        if (!check(Semicolon)) {
            condition = parseExpr();
        }

        consume(Semicolon);

        var update:Statement = null;
        if (!check(RParen)) {
            update = parseForAssignment();
        }

        consume(RParen);
        var body = parseStatement();
        return SFor(init, condition, update, body);
    }

    function parseForAssignment():Statement {
        var expr = parseExpr();
        if (check(Assign)) {
            consume(Assign);
            return SAssignExpr(expr, parseExpr());
        }
        switch (peek().type) {
            case Unknown(op) if (["+=", "-=", "*=", "/=", "%="].contains(op)):
                consume(null); return SCompoundAssign(expr, op.charAt(0), parseExpr());
            default:
        }
        return switch (expr) {
            case ECall(func, args): SCall(func, args);
            case EUpdate(_, _, _): SExpr(expr);
            default: throw error("Expected assignment or function call", peek());
        };
    }

    function parseBlock():Statement {
        consume(LBrace);
        var stmts = [];
        while (!check(RBrace) && !isEOF()) {
            parseRecovering(stmts, true);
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

    function isIdentifier():Bool {
        if (isEOF()) return false;
        var t = peek().type;
        var idx = Type.enumIndex(t);
        return idx == 24 || (idx >= 25 && idx <= 28);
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

    function checkLogicalOp():Bool {
        if (isEOF()) return false;
        var t = peek().type;
        return switch(t) {
            case Unknown("&&") | Unknown("||") | Unknown("^") | KwdAnd | KwdOr | KwdXor: true;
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
            case Unknown("*") | Unknown("/") | Unknown("%"): true;
            default: false;
        }
    }

    function isEOF():Bool return Type.enumIndex(peek().type) == Type.enumIndex(EOF);

    function parseType():String {
        var token = consume(null);
        switch (token.type) {
            case KwdFn:
                consume(LParen);
                var types:Array<String> = [];
                if (!check(RParen)) { types.push(parseType()); while (check(Comma)) { consume(Comma); types.push(parseType()); } }
                consume(RParen); consume(Colon);
                return CallbackType.make(types, parseType());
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

