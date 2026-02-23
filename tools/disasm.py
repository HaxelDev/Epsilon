import sys
from struct import unpack_from

opnames = {
    0x00:'HALT',0x01:'PUSH_INT',0x12:'PUSH_FLOAT',0x13:'PUSH_BOOL',0x1A:'PUSH_NULL',
    0x02:'ADD',0x03:'SUB',0x04:'MUL',0x05:'DIV',
    0x14:'LT',0x15:'GT',0x16:'LE',0x17:'GE',0x18:'EQ',0x19:'NE',
    0x06:'PRINT',0x25:'READLN',
    0x07:'CALL',0x0E:'CALL_ARGS',0x08:'STORE',0x09:'LOAD',0x0F:'STORE_GLOBAL',0x10:'LOAD_GLOBAL',
    0x0A:'JMP',0x11:'JMP_IF_FALSE',0x0B:'RET',
    0x0C:'PUSH_STRING',0x0D:'RETVAL',0x1B:'CALL_MEMBER',
    0x1F:'LOAD_FIELD',0x20:'STORE_FIELD',0x1C:'PUSH_ARRAY',0x1D:'ARRAY_GET',0x1E:'ARRAY_SET',0x21:'PUSH_OBJECT',
    0x22:'STORE_FUNC_INFO'
}

if __name__=='__main__':
    path='out.bc'
    if len(sys.argv)>1: path=sys.argv[1]
    data=open(path,'rb').read()
    if len(data)<9:
        print('file too small')
        sys.exit(1)
    magic = data[0:3]
    ver = data[3]
    code_len = int.from_bytes(data[5:9],'little')
    print('magic',magic,'ver',ver,'code_len',code_len)
    code = data[9:9+code_len]
    i=0
    while i < len(code):
        b = code[i]
        name = opnames.get(b,hex(b))
        print(f"{i:04d}: {b:02X} {name}", end='')
        i+=1
        if b==0x01:
            val = int.from_bytes(code[i:i+4],'little',signed=True)
            print(' ',val)
            i+=4
        elif b==0x12:
            import struct
            val = struct.unpack_from('<d', code, i)[0]
            print(' ',val)
            i+=8
        elif b==0x13:
            val = code[i]
            print(' ', bool(val))
            i+=1
        elif b==0x1A: print('');
        elif b==0x02 or b==0x03 or b==0x04 or b==0x05 or b==0x14 or b==0x15 or b==0x16 or b==0x17 or b==0x18 or b==0x19:
            print('');
        elif b==0x06: print('');
        elif b==0x25: print('');
        elif b==0x07:
            addr = int.from_bytes(code[i:i+4],'little')
            i+=4
            locals = code[i]
            i+=1
            print(' addr',addr,'locals',locals)
        elif b==0x0E:
            addr = int.from_bytes(code[i:i+4],'little')
            i+=4
            locals = code[i]; i+=1
            argCount = code[i]; i+=1
            print(' addr',addr,'locals',locals,'argCount',argCount)
        elif b==0x08 or b==0x09:
            slot = code[i]; i+=1; print(' slot',slot)
        elif b==0x0F or b==0x10:
            ln = int.from_bytes(code[i:i+4],'little'); i+=4; s = code[i:i+ln].decode('utf8'); i+=ln; print('"'+s+'"')
        elif b==0x0A:
            addr = int.from_bytes(code[i:i+4],'little'); i+=4; print(' addr',addr)
        elif b==0x11:
            addr = int.from_bytes(code[i:i+4],'little'); i+=4; print(' addr',addr)
        elif b==0x0B or b==0x0D:
            print('')
        elif b==0x0C:
            ln = int.from_bytes(code[i:i+4],'little'); i+=4
            s = code[i:i+ln].decode('utf8'); i+=ln
            print('"'+s+'"')
        elif b==0x1B:
            argCount = code[i]; i+=1; print(' argCount',argCount)
        elif b==0x1F:
            print('')
        elif b==0x20:
            print('')
        elif b==0x1C:
            ln = int.from_bytes(code[i:i+4],'little'); i+=4; print(' len',ln)
        elif b==0x1D or b==0x1E:
            print('')
        elif b==0x21:
            print('')
        elif b == 0x22:
            ln = int.from_bytes(code[i:i+4],'little'); i+=4
            s = code[i:i+ln].decode('utf8'); i+=ln
            addr = int.from_bytes(code[i:i+4],'little'); i+=4
            locals = code[i]; i+=1
            print(' "'+s+'" addr',addr,'locals',locals)
        else:
            print('')
