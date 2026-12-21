package core;

class Frame {
    public var returnPC:Int;
    public var locals:Array<Dynamic>;
    public var jitSampleAddress:Int = -1;
    public var jitSampleStart:Float = 0.0;

    public function new(returnPC:Int, localsCount:Int) {
        this.returnPC = returnPC;
        this.locals = [for (_ in 0...localsCount) null];
    }
}
