package core.jit;

// Short leaf functions take the VM inline path. Longer leaves can be
// measured for a bounded warm-up window. Clocks are not consulted once
// the decision is made, nor when profiling is active (instrumentation
// biases the interpreter's per-instruction costs).
class JitProfitability {
    public static inline var MIN_BASELINE:Int=8;
    public static inline var MAX_BASELINE:Int=24;
    public static inline var NATIVE_SAMPLES:Int=32;
    public var interpreterSamples(default,null):Int=0;
    public var nativeSamples(default,null):Int=0;
    public var interpreterSeconds(default,null):Float=0;
    public var nativeSeconds(default,null):Float=0;

    public function new() {}

    public function observeInterpreter(seconds:Float):Void {
        if (interpreterSamples>=MAX_BASELINE || seconds<0 || !Math.isFinite(seconds)) return;
        interpreterSamples++;
        interpreterSeconds+=seconds;
    }

    public function observeNative(seconds:Float):Void {
        if (nativeSamples>=NATIVE_SAMPLES || seconds<0 || !Math.isFinite(seconds)) return;
        nativeSamples++;
        nativeSeconds+=seconds;
    }

    public function shouldReject():Bool {
        if (interpreterSamples<MIN_BASELINE || nativeSamples<NATIVE_SAMPLES ||
            interpreterSeconds<=0) return false;
        // Conservative: require >25% loss AND a measurable aggregate gap
        // over the sample window, rather than a single noisy clock reading.
        var expected=interpreterSeconds*nativeSamples/interpreterSamples;
        return nativeSeconds>expected*1.25 && nativeSeconds-expected>0.000010;
    }
}
