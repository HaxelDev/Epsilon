package core;
import sys.FileSystem;
import sys.io.File;
import core.ByteCode.DebugLocation;
class DebugSession {
    var dir:String;
    var mode:String = "continue";
    var depth:Int = 0;
    var last:String = "";
    var lastPC:Int = -1;
    var serial:Int = 0;
    var first:Bool = true;
    var active:Bool = true;
    var config:Dynamic = null;
    var nextPoll:Float = 0;
    var lastHeartbeat:Float = 0;
    var heartbeat:Dynamic = null;
    var pausePending:Bool = false;
    var breakKeys = new haxe.ds.StringMap<Bool>();
    var normalized = new haxe.ds.StringMap<String>();
    var budget:Int = 0;
    function poll(force:Bool = false):Void {
        var now = Sys.time();
        if (!force && now < nextPoll) return;
        nextPoll = now + 0.1;
        if (!FileSystem.exists(dir) || FileSystem.exists(dir + "/terminate")) Sys.exit(0);
        var beat:Dynamic = read("heartbeat.json");
        if (beat != null && beat.tick != heartbeat) { heartbeat = beat.tick; lastHeartbeat = now; }
        if (now - lastHeartbeat > 10) { Sys.stderr().writeString("[EDB] Adapter heartbeat lost\n"); Sys.exit(1); }
        var next:Dynamic = read("config.json");
        if (next != null) {
            config = next;
            breakKeys = new haxe.ds.StringMap<Bool>();
            var breaks:Array<Dynamic> = cast config.breakpoints;
            if (breaks != null) for (b in breaks) breakKeys.set(norm(b.file) + ":" + b.line,true);
        }
        if (FileSystem.exists(dir + "/pause")) { FileSystem.deleteFile(dir + "/pause"); pausePending = true; }
    }
    public function new(dir:String) { this.dir = dir; }
    public function ready(locations:Array<DebugLocation>):Void {
        var lines = [for (loc in locations) {file:norm(loc.file),line:loc.line}];
        write("ready.json", {protocol:3,locations:lines});
        var deadline = Sys.time() + 60;
        while (FileSystem.exists(dir) && !FileSystem.exists(dir + "/start.json")) {
            if (Sys.time() > deadline) throw "EDB: adapter handshake timed out";
            Sys.sleep(0.03);
        }
        if (!FileSystem.exists(dir)) throw "EDB: adapter disconnected";
        lastHeartbeat = Sys.time();
        poll(true);
    }
    function describe(name:String,v:Dynamic,level:Int):Dynamic {
        var children:Array<Dynamic> = [];
        if (--budget < 0) return {name:name,value:"<snapshot limit>",type:"dyn",children:children};
        var kind = "dyn";
        var display = "null";
        if (v != null) {
            if (Std.isOfType(v,String)) { kind = "str"; display = haxe.Json.stringify(v); }
            else if (Std.isOfType(v,Bool)) { kind = "bool"; display = Std.string(v); }
            else if (Std.isOfType(v,Int)) { kind = "int"; display = Std.string(v); }
            else if (Std.isOfType(v,Float)) { kind = "float"; display = Std.string(v); }
            else if (Std.isOfType(v,Array)) {
                var a:Array<Dynamic> = cast v; kind = "array"; display = "array(" + a.length + ")";
                if (level < 3) for (i in 0...Std.int(Math.min(a.length,128))) children.push(describe(Std.string(i),a[i],level+1));
            } else if (Std.isOfType(v,EpsilonMap)) {
                var m:EpsilonMap = cast v; var keys:Array<Dynamic> = cast m.invoke("keys",[]);
                kind = "map"; display = "map(" + keys.length + ")";
                if (level < 3) for (i in 0...Std.int(Math.min(keys.length,128))) children.push(describe(Std.string(keys[i]),m.get(keys[i]),level+1));
            } else if (Reflect.isObject(v)) {
                var tag = Reflect.field(v,"__tag__"); kind = tag == null ? "object" : Std.string(tag); display = kind;
                if (level < 3) { var fields = Reflect.fields(v); fields.sort(Reflect.compare); for (i in 0...Std.int(Math.min(fields.length,50))) { var f = fields[i]; if (f != "__tag__") children.push(describe(f,Reflect.field(v,f),level+1)); } }
            } else display = "<opaque>";
        }
        if (display.length > 500) display = display.substr(0,500) + "...";
        return {name:name,value:display,type:kind,children:children};
    }
    function read(name:String):Dynamic {
        try { return haxe.Json.parse(File.getContent(dir + "/" + name)); } catch (e:Dynamic) { return null; }
    }
    function write(name:String, value:Dynamic):Void {
        var p = dir + "/" + name;
        File.saveContent(p + ".tmp", haxe.Json.stringify(value));
        FileSystem.rename(p + ".tmp", p);
    }
    function norm(p:String):String {
        if (normalized.exists(p)) return normalized.get(p);
        var s = haxe.io.Path.normalize(FileSystem.absolutePath(p)).split("\\").join("/");
        if (Sys.systemName() == "Windows") s = s.toLowerCase();
        normalized.set(p,s); return s;
    }
    public function visit(loc:DebugLocation, frames:Array<Frame>, locations:haxe.ds.IntMap<DebugLocation>):Void {
        if (!active) return;
        poll();
        var d = frames.length;
        var key = norm(loc.file) + ":" + loc.line + ":" + d;
        var changed = key != last || loc.pc <= lastPC;
        last = key; lastPC = loc.pc;
        var reason:String = null;
        if (first && config != null && config.stopOnEntry == true) reason = "entry";
        first = false;
        if (reason == null && changed && breakKeys.exists(norm(loc.file) + ":" + loc.line)) reason = "breakpoint";
        if (pausePending) { pausePending = false; reason = "pause"; }
        if (reason == null && changed && (mode == "stepIn" || (mode == "next" && d <= depth) || (mode == "stepOut" && d < depth))) reason = "step";
        if (reason == null) return;
        budget = 4000;
        var trace:Array<Dynamic> = [];
        var i = d - 1;
        var current = loc;
        while (i >= 1 && current != null) {
            var vars:Array<Dynamic> = [];
            for (s in current.slots) if (s.slot >= 0 && s.slot < frames[i].locals.length) {
                var v = frames[i].locals[s.slot];
                vars.push(describe(s.name,v,0));
            }
            trace.push({name:current.functionName,file:norm(current.file),line:current.line,variables:vars});
            var ret = frames[i].returnPC;
            i--;
            current = null;
            if (ret >= 0) for (candidate in locations) if (candidate.pc < ret && (current == null || candidate.pc > current.pc)) current = candidate;
        }
        serial++;
        write("stop-" + serial + ".json", {reason:reason,frames:trace});
        while (true) {
            poll();
            var cmd:Dynamic = read("resume-" + serial + ".json");
            if (cmd != null) { mode = cmd.mode; depth = d; return; }
            Sys.sleep(0.03);
        }
    }
}
