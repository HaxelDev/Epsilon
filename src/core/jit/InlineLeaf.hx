package core.jit;

import core.OpCode;

// A tiny, pure, verified leaf expression. It executes directly at the
// resolved call boundary, reading arguments from the existing stack.
// No new VM frame, operand array, machine-code block or result object.
private typedef LeafArg = {
    var slot:Int; // -1 = constant
    var value:Dynamic;
}

private class LeafNode {
    public var op:Int; // -1 = operand
    public var arg:LeafArg;
    public var left:Null<LeafNode>;
    public var right:Null<LeafNode>;

    public function new(op:Int,arg:LeafArg,left:Null<LeafNode>,right:Null<LeafNode>) {
        this.op=op;
        this.arg=arg;
        this.left=left;
        this.right=right;
    }
}

class InlineLeaf {
    var maxSlot:Int;
    var shape:Int = 0; // 0 constant/operand, 1 binary, 2 (a*b)+c, 3 a+(b*c)
    var a:LeafArg;
    var b:LeafArg;
    var c:LeafArg;
    var outer:OpCode;
    var inner:OpCode;
    public var folded(default,null):Int=0;

    function new(maxSlot:Int) this.maxSlot=maxSlot;

    static inline function leaf(arg:LeafArg):LeafNode
        return new LeafNode(-1,arg,null,null);

    static inline function constant(value:Dynamic):LeafNode
        return leaf({slot:-1,value:value});

    static function evaluateOp(op:OpCode,left:Dynamic,right:Dynamic):Dynamic {
        if (left==null || right==null) return null;
        return switch (op) {
            case ADD,SUB,MUL,DIV: NumericKinds.arithmetic(op,left,right);
            case LT,GT,LE,GE,EQ,NE: NumericKinds.comparison(op,left,right);
            default: null;
        };
    }

    public static function build(plan:NumericPlan):Null<InlineLeaf> {
        if (plan.mode!=2 && plan.mode!=3) return null;
        var result=new InlineLeaf(plan.maxSlot);
        var values:Array<LeafNode>=[];
        var operations=0;
        var i=0;
        while (i<plan.program.length) {
            var op=plan.program[i++];
            var arg=plan.program[i++];
            switch (op) {
                case 0x01: values.push(constant(arg));
                case 0x12: values.push(constant(NumericKinds.boxNumber(plan.constants[arg])));
                case 0x09: values.push(leaf({slot:arg,value:null}));
                case 0x02,0x03,0x04,0x05,0x14,0x15,0x16,0x17,0x18,0x19:
                    operations++;
                    // Keep the optimized call path predictable and bounded.
                    if (operations>2 || values.length<2) return null;
                    var right=values.pop();
                    var left=values.pop();
                    // Fold only exact integer operations/comparisons. Float
                    // operations still execute at the original call boundary.
                    var folded:Dynamic=null;
                    if (left.op==-1 && right.op==-1 && left.arg.slot==-1 && right.arg.slot==-1 &&
                        op!=0x05 && NumericKinds.isInteger(left.arg.value) &&
                        NumericKinds.isInteger(right.arg.value)) {
                        folded=evaluateOp(cast op,left.arg.value,right.arg.value);
                    }
                    if (folded!=null) {
                        values.push(constant(folded));
                        result.folded++;
                    } else values.push(new LeafNode(op,null,left,right));
                case 0x0D:
                    if (i!=plan.program.length || values.length!=1) return null;
                    var root=values.pop();
                    if (root.op==-1) {
                        result.a=root.arg;
                    } else if (root.left.op==-1 && root.right.op==-1) {
                        result.shape=1;
                        result.outer=cast root.op;
                        result.a=root.left.arg; result.b=root.right.arg;
                    } else if (root.left.op!=-1 && root.right.op==-1 &&
                        root.left.left.op==-1 && root.left.right.op==-1) {
                        result.shape=2;
                        result.outer=cast root.op; result.inner=cast root.left.op;
                        result.a=root.left.left.arg; result.b=root.left.right.arg; result.c=root.right.arg;
                    } else if (root.left.op==-1 && root.right.op!=-1 &&
                        root.right.left.op==-1 && root.right.right.op==-1) {
                        result.shape=3;
                        result.outer=cast root.op; result.inner=cast root.right.op;
                        result.a=root.left.arg; result.b=root.right.left.arg; result.c=root.right.right.arg;
                    } else return null;
                    return result;
                default: return null;
            }
        }
        return null;
    }

    static inline function read(arg:LeafArg,stack:Array<Dynamic>,base:Int,count:Int,
        offset:Int,captures:Null<Array<Dynamic>>):Dynamic {
        if (arg.slot<0) return arg.value;
        if (arg.slot<offset)
            return captures!=null && arg.slot<captures.length ? captures[arg.slot] : null;
        var n=arg.slot-offset;
        return n<count ? stack[base+n] : null;
    }

    // Null means "execute the original bytecode"; false and zero are valid
    // results. The caller must not pop arguments until this succeeds.
    public function evaluate(stack:Array<Dynamic>,count:Int,offset:Int,
        frameSize:Int,captures:Null<Array<Dynamic>>):Dynamic {
        var base=stack.length-count;
        if (base<0 || count<0 || offset<0 || frameSize<offset+count ||
            maxSlot>=frameSize) return null;
        var left=read(a,stack,base,count,offset,captures);
        if (shape==0) return left;
        var right=read(b,stack,base,count,offset,captures);
        if (shape==1) return evaluateOp(outer,left,right);
        var third=read(c,stack,base,count,offset,captures);
        return shape==2 ? evaluateOp(outer,evaluateOp(inner,left,right),third) :
            evaluateOp(outer,left,evaluateOp(inner,right,third));
    }
}
