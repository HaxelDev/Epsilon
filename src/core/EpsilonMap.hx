package core;
class EpsilonMap {
    var ks:Array<Dynamic> = [];
    var vs:Array<Dynamic> = [];
    public function new() {}
    function index(k:Dynamic):Int {
        for (i in 0...ks.length) {
            var stored = ks[i];
            if (Std.isOfType(k, String)) {
                if (Std.isOfType(stored, String) && (cast stored:String) == (cast k:String)) return i;
            } else if (Std.isOfType(k, Bool)) {
                if (Std.isOfType(stored, Bool) && (cast stored:Bool) == (cast k:Bool)) return i;
            } else if (Std.isOfType(k, Int)) {
                if (!Std.isOfType(stored, Bool) && Std.isOfType(stored, Int) && (cast stored:Int) == (cast k:Int)) return i;
            }
        }
        return -1;
    }
    public function get(k:Dynamic):Dynamic {
        var i = index(k); if (i < 0) throw "Map key not found: " + Std.string(k); return vs[i];
    }
    public function set(k:Dynamic,v:Dynamic):Void {
        if (!(Std.isOfType(k,String) || Std.isOfType(k,Int) || Std.isOfType(k,Bool))) throw "Invalid map key";
        var i = index(k); if (i < 0) { ks.push(k); vs.push(v); } else vs[i] = v;
    }
    public function invoke(m:String,a:Array<Dynamic>):Dynamic {
        return switch(m) {
            case "get": get(a[0]);
            case "set": set(a[0],a[1]); null;
            case "has": index(a[0]) >= 0;
            case "remove": var i = index(a[0]); if (i >= 0) { ks.splice(i,1); vs.splice(i,1); } i >= 0;
            case "keys": ks.copy();
            case "values": vs.copy();
            case "size": ks.length;
            case "clear": ks = []; vs = []; null;
            default: throw "Unknown map method: " + m;
        };
    }
}
