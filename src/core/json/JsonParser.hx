package core.json;
import core.json.JsonToken;
class JsonParser {
    var lexer:JsonLexer;
    var token:JsonToken;
    public function new(source:String) { lexer = new JsonLexer(source); token = lexer.next(); }
    function advance() token = lexer.next();
    function fail(message:String):Dynamic return lexer.fail(message,lexer.tokenPos);
    function expect(t:JsonToken) { if (token != t) fail('Expected $t'); advance(); }
    public function parse():Dynamic { var result = value(0); if (token != End) fail("Trailing content"); return result; }
    function value(depth:Int):Dynamic {
        if (depth > 256) return fail("Maximum nesting exceeded");
        return switch(token) {
            case Text(s): advance(); s;
            case Number(n): advance(); n;
            case TrueValue: advance(); true;
            case FalseValue: advance(); false;
            case NullValue: advance(); null;
            case LBracket:
                advance(); var a:Array<Dynamic> = [];
                if (token != RBracket) { a.push(value(depth+1)); while(token == Comma) { advance(); a.push(value(depth+1)); } }
                expect(RBracket); a;
            case LBrace:
                advance(); var o = new haxe.ds.StringMap<Dynamic>();
                if (token != RBrace) {
                    while(true) {
                        var key = switch(token) { case Text(s): s; default: fail("Expected object key"); };
                        advance(); expect(Colon); o.set(key,value(depth+1));
                        if (token != Comma) break; advance();
                    }
                }
                expect(RBrace); o;
            default: fail("Expected JSON value");
        };
    }
}
