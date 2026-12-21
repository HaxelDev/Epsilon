package core;

// VM event counters are not an allocator: heap ownership remains with hxcpp.
class RuntimeMemory {
    public var framesCreated:Float = 0;
    public var framesReused:Float = 0;
    public var objectsCreated:Float = 0;
    public var arraysCreated:Float = 0;
    public var mapsCreated:Float = 0;
    public var callbacksCreated:Float = 0;
    public var explicitCollections:Float = 0;
    public var explicitGcMs:Float = 0;
    public var sampledPeakBytes(default,null):Float = -1;
    public var peakStack(default,null):Int = 0;
    public var peakFrames(default,null):Int = 0;

    public function new() {}

    public static function supported():Bool {
        #if cpp
        return true;
        #else
        return false;
        #end
    }

    public static function usedBytes():Float {
        #if cpp
        return cpp.vm.Gc.memInfo64(cpp.vm.Gc.MEM_INFO_CURRENT);
        #else
        return -1;
        #end
    }

    public static function liveBytes():Float {
        #if cpp
        return cpp.vm.Gc.memInfo64(cpp.vm.Gc.MEM_INFO_USAGE);
        #else
        return -1;
        #end
    }

    public static function reservedBytes():Float {
        #if cpp
        return cpp.vm.Gc.memInfo64(cpp.vm.Gc.MEM_INFO_RESERVED);
        #else
        return -1;
        #end
    }

    public inline function observeStack(stack:Int,frames:Int):Void {
        if (stack>peakStack) peakStack=stack;
        if (frames>peakFrames) peakFrames=frames;
    }

    public function sample():Void {
        var used=usedBytes();
        if (used>sampledPeakBytes) sampledPeakBytes=used;
    }

    public function collect():Float {
        #if cpp
        sample();
        var start=haxe.Timer.stamp();
        cpp.vm.Gc.run(true);
        var ms=(haxe.Timer.stamp()-start)*1000.0;
        explicitCollections++;
        explicitGcMs+=ms;
        sample();
        return ms;
        #else
        return -1;
        #end
    }

    public function snapshot(pooledFrames:Int,stack:Int,frames:Int):Dynamic {
        observeStack(stack,frames);
        sample();
        return {
            heapAvailable:supported(), usedBytes:usedBytes(),
            liveBytesEstimate:liveBytes(), reservedBytes:reservedBytes(),
            sampledPeakBytes:sampledPeakBytes,
            operandStack:stack, activeFrames:frames, pooledFrames:pooledFrames,
            peakStack:peakStack, peakFrames:peakFrames,
            framesCreated:framesCreated, framesReused:framesReused,
            objectsCreated:objectsCreated, arraysCreated:arraysCreated,
            mapsCreated:mapsCreated, callbacksCreated:callbacksCreated,
            explicitCollections:explicitCollections, explicitGcMs:explicitGcMs
        };
    }
}
