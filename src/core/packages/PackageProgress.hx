package core.packages;

import haxe.Timer;

using StringTools;

/** Byte-driven progress. The percentage is omitted until the actual total is known. */
class PackageProgress {
    public var received(default, null):Float = 0.0;

    var label:String;
    var total:Float;
    var started:Float;
    var last:Float = -100.0;
    var lastWidth:Int = 0;
    var closed:Bool = false;
    var live:Bool;

    public function new(label:String, total:Float = -1.0) {
        this.label = PackageView.clean(label);
        this.total = total;
        this.started = Timer.stamp();
        this.live = PackageConsole.live() && PackageConsole.columns() >= 48;
    }

    public function setTotal(bytes:Float):Void {
        total = bytes >= 0.0 && Math.isFinite(bytes) ? bytes : -1.0;
    }

    public function advance(bytes:Float):Void {
        update(received + bytes);
    }

    public function update(bytes:Float):Void {
        if (closed) return;
        received = Math.max(0.0, bytes);
        var now = Timer.stamp();
        if (now - last < (live ? 0.1 : 2.0)) return;
        last = now;
        render(false, false);
    }

    public function finish():Void {
        if (closed) return;
        render(true, false);
        closed = true;
    }

    public function fail():Void {
        if (closed) return;
        render(true, true);
        closed = true;
    }

    public static function formatBytes(bytes:Float):String {
        var value = Math.max(0.0, bytes);
        var unit = 0;
        var units = ["B", "KiB", "MiB", "GiB", "TiB"];
        while (value >= 1024.0 && unit < units.length - 1) {
            value /= 1024.0;
            unit++;
        }
        if (unit == 0) return Std.string(Std.int(value)) + " B";
        // Always show one decimal place, including trailing zero.
        var tenths = Std.int(Math.round(value * 10.0));
        return Std.string(Std.int(tenths / 10)) + "." + Std.string(tenths % 10) + " " + units[unit];
    }

    public static function percent(bytes:Float, total:Float):Int {
        if (total < 0.0 || !Math.isFinite(total)) return -1;
        if (total == 0.0) return bytes == 0.0 ? 100 : -1;
        return Std.int(Math.min(100.0, Math.max(0.0, Math.floor(bytes / total * 100.0))));
    }

    static function eta(seconds:Float):String {
        if (!Math.isFinite(seconds) || seconds < 0.0 || seconds >= 86400.0) return "--";
        var rounded = Std.int(Math.ceil(seconds));
        var minutes = Std.int(rounded / 60);
        return Std.string(minutes) + "m " + Std.string(rounded % 60).lpad("0", 2) + "s";
    }

    function render(finalLine:Bool, failed:Bool):Void {
        var elapsed = Math.max(0.001, Timer.stamp() - started);
        var speed = received / elapsed;
        var known = total >= 0.0 && received <= total;
        var pct = known ? percent(received, total) : -1;
        var details = formatBytes(received);
        if (known) details += " / " + formatBytes(total);
        details += "  " + formatBytes(speed) + "/s";
        if (!finalLine && known && speed > 0.0) details += "  ETA " + eta((total - received) / speed);

        var prefix = "  " + label + " ";
        var suffix = finalLine ? (failed ? "  FAILED" : "  DONE") : "";
        var width = live ? PackageConsole.columns() : 100;
        // Leave one character so the terminal does not automatically wrap.
        var maxBar = width - prefix.length - details.length - suffix.length - 9;
        if (maxBar < 8 && !finalLine && known && speed > 0.0) {
            // Drop ETA in narrow terminals before shrinking the bar.
            details = formatBytes(received) + " / " + formatBytes(total) + "  " + formatBytes(speed) + "/s";
            maxBar = width - prefix.length - details.length - suffix.length - 9;
        }
        var plainBar = "";
        var coloredBar = "";
        if (pct >= 0) {
            if (maxBar >= 8) {
                var barWidth = Std.int(Math.min(24, maxBar));
                var filled = Std.int(pct * barWidth / 100);
                var done = "".rpad("#", filled);
                var rest = "".rpad("-", barWidth - filled);
                plainBar = "[" + done + rest + "] " + Std.string(pct).lpad(" ", 3) + "% ";
                coloredBar = "[" + PackageConsole.paint(done, failed ? "91" : "92") + PackageConsole.paint(rest, "90") + "] "
                    + Std.string(pct).lpad(" ", 3) + "% ";
            } else {
                plainBar = Std.string(pct) + "% ";
                coloredBar = PackageConsole.paint(plainBar, failed ? "91" : "92");
            }
        }
        if (live && prefix.length + plainBar.length + details.length + suffix.length >= width) {
            // Compact label and byte count if a window is resized very narrow.
            prefix = "  ";
            details = formatBytes(received);
        }
        var plain = prefix + plainBar + details + suffix;
        var display = prefix + coloredBar + details
            + (finalLine ? PackageConsole.paint(suffix, failed ? "91" : "92") : "");
        var out = Sys.stdout();
        if (live) {
            out.writeString("\r" + display + "".rpad(" ", Std.int(Math.max(0, Math.min(lastWidth, width - 1) - plain.length))));
            lastWidth = plain.length;
            if (finalLine) out.writeString("\n");
        } else {
            // Redirected output contains real, throttled snapshots, no CR or ANSI.
            out.writeString(display + "\n");
        }
        out.flush();
    }
}
