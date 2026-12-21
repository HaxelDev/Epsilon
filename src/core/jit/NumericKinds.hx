package core.jit;

import core.OpCode;
import haxe.ds.IntMap;

// Shared VM/JIT number semantics. Exact finite Int32 values are canonical
// integers (except IEEE negative zero). Other numeric values are doubles.
// Integer overflow still uses the VM's original Dynamic operation.
class NumericKinds {
    public static function supportedArithmetic():IntMap<Bool> {
        var ops = new IntMap<Bool>();
        ops.set(0x02,true); ops.set(0x03,true); ops.set(0x04,true);
        return ops;
    }

    public static inline function negativeZero(n:Float):Bool {
        return n == 0.0 && 1.0/n < 0;
    }

    public static inline function integral(n:Float):Bool {
        return n >= -2147483648.0 && n <= 2147483647.0 &&
            n == Std.int(n) && !negativeZero(n);
    }

    // Classify boxed values once per operand. Type.typeof already
    // distinguishes TBool/TNull/TClass from TInt/TFloat.
    static inline function kind(value:Dynamic):Int {
        return switch (Type.typeof(value)) {
            case TInt: 0;
            case TFloat: 1;
            default: -1;
        };
    }

    public static inline function isNumber(value:Dynamic):Bool {
        return kind(value)>=0;
    }

    public static function isInteger(value:Dynamic):Bool {
        var k=kind(value);
        if (k==0) return true;
        if (k!=1) return false;
        var n:Float=value;
        return integral(n);
    }

    public static inline function toInt(value:Dynamic):Int {
        return kind(value)==0 ? (cast value:Int) : Std.int(value);
    }

    public static function boxNumber(n:Float):Dynamic {
        if (integral(n)) {
            var i:Int = Std.int(n);
            return (i:Dynamic);
        }
        return (n:Dynamic);
    }

    public static function nativeNumber(value:Dynamic):Bool {
        var k=kind(value);
        if (k<0) return false;
        var n:Float=value;
        if (!Math.isFinite(n) || negativeZero(n)) return false;
        // Exact integer-valued Float boxes obey the same VM arithmetic
        // and comparison rules. NumericPlan now preserves the original
        // Dynamic value for unmodified copies and raw function returns.
        return true;
    }

    // Shared arithmetic with JIT 0.2.0 semantics. Do not repeatedly ask
    // hxcpp for the type of the same boxed value on every operation.
    public static function arithmetic(op:OpCode,a:Dynamic,b:Dynamic):Dynamic {
        var ka=kind(a);
        if (ka<0) return null;
        var kb=kind(b);
        if (kb<0) return null;

        var left:Float=a;
        var right:Float=b;
        if (op==OpCode.DIV && right==0.0) return null;
        if ((ka!=0 && !Math.isFinite(left)) || (kb!=0 && !Math.isFinite(right)))
            return null;

        var result:Float=switch (op) {
            case ADD: left+right;
            case SUB: left-right;
            case MUL: left*right;
            case DIV: left/right;
            default: return null;
        };

        if (op!=OpCode.DIV && (ka==0 || integral(left)) && (kb==0 || integral(right))) {
            if (!(result>=-2147483648.0 && result<=2147483647.0)) return null;
            // All integer operations in range are represented exactly by
            // IEEE double, so one typed conversion is sufficient. It also
            // normalizes an all-integer multiply by zero to +0.
            var exact:Int=Std.int(result);
            return (exact:Dynamic);
        }
        if (!Math.isFinite(result) || negativeZero(result)) return null;
        return boxNumber(result);
    }

    public static function comparison(op:OpCode,a:Dynamic,b:Dynamic):Null<Bool> {
        if (kind(a)<0 || kind(b)<0) return null;
        var left:Float = a;
        var right:Float = b;
        return switch (op) {
            case LT: left < right;
            case GT: left > right;
            case LE: left <= right;
            case GE: left >= right;
            case EQ: left == right;
            case NE: left != right;
            default: null;
        };
    }
}
