package core;

class Frame {
    public var returnPC:Int;
    public var locals:Array<Dynamic>;

    public function new(returnPC:Int, localsCount:Int) {
        this.returnPC = returnPC;
        this.locals = [for (_ in 0...localsCount) null];
    }
}
