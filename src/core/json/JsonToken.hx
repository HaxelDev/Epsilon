package core.json;
enum JsonToken {
    LBrace; RBrace; LBracket; RBracket; Colon; Comma;
    Text(value:String); Number(value:Float); TrueValue; FalseValue; NullValue; End;
}
