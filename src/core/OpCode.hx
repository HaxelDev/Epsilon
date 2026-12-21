package core;

enum abstract OpCode(Int) from Int to Int {
    var HALT        = 0x00;

    var PUSH_INT    = 0x01;
    var PUSH_FLOAT  = 0x12;
    var PUSH_BOOL   = 0x13;
    var PUSH_NULL   = 0x1A;
    var ADD         = 0x02;
    var SUB         = 0x03;

    var MUL         = 0x04;
    var DIV         = 0x05;

    var LT          = 0x14;
    var GT          = 0x15;
    var LE          = 0x16;
    var GE          = 0x17;
    var EQ          = 0x18;
    var NE          = 0x19;

    var AND         = 0x25;
    var OR          = 0x26;
    var XOR         = 0x27;

    var PRINT       = 0x06;

    var CALL        = 0x07;
    var CALL_ARGS   = 0x0E;
    var STORE       = 0x08;
    var LOAD        = 0x09;
    var STORE_GLOBAL = 0x0F;
    var LOAD_GLOBAL = 0x10;

    var JMP         = 0x0A;
    var JMP_IF_FALSE = 0x11;
    var RET         = 0x0B;

    var PUSH_STRING = 0x0C;
    var RETVAL      = 0x0D;

    var CALL_MEMBER = 0x1B;

    var LOAD_FIELD  = 0x1F;
    var STORE_FIELD = 0x20;

    var PUSH_ARRAY  = 0x1C;
    var ARRAY_GET   = 0x1D;
    var ARRAY_SET   = 0x1E;
    var PUSH_OBJECT = 0x21;
    var DUP         = 0x23;
    var CALL_NATIVE = 0x24;

    var STORE_FUNC_INFO = 0x22;
    var MAKE_CALLBACK = 0x28;
    var CALL_CALLBACK = 0x29;
    var MOD = 0x2A;
    var POP = 0x2B;
    var PUSH_MAP = 0x2C;
}
