package core.stdlib;

import sys.net.Host;
import sys.net.Socket;
import haxe.ds.IntMap;
import haxe.ds.StringMap;

class NetworkRuntime {
    public static function register(vm:VM):Void {
        var headers = new StringMap<String>();
        var status = 0;
        var httpError = "";
        var timeout = 10.0;
        var sockets = new IntMap<Socket>();
        var nextId = 1;
        var socketError = "";

        function request(url:String, body:Null<String>, contentType:String):String {
            status = 0;
            httpError = "";
            var result = "";
            try {
                if (!StringTools.startsWith(url, "http://") && !StringTools.startsWith(url, "https://")) throw "Expected HTTP or HTTPS URL";
                var h = new sys.Http(url);
                h.cnxTimeout = timeout;
                for (key in headers.keys()) h.setHeader(key, headers.get(key));
                if (body != null) {
                    h.setHeader("Content-Type", contentType);
                    h.setPostData(body);
                }
                h.onStatus = function(code) { status = code; };
                h.onData = function(data) { result = data; };
                h.onError = function(message) { httpError = message; };
                h.request(body != null);
            } catch (e:Dynamic) { httpError = Std.string(e); }
            return result;
        }
        vm.addNative("std_http_get", a -> request(a[0], null, ""));
        vm.addNative("std_http_post", a -> request(a[0], a[1], a[2]));
        vm.addNative("std_http_status", a -> status);
        vm.addNative("std_http_error", a -> httpError);
        vm.addNative("std_http_timeout", a -> { if (a[0] > 0) timeout = a[0]; return null; });
        vm.addNative("std_http_header", a -> { headers.set(a[0], a[1]); return null; });
        vm.addNative("std_http_clear", a -> { headers.clear(); return null; });

        function lookup(id:Int):Socket {
            var s = sockets.get(id);
            if (s == null) throw "Invalid socket handle: " + id;
            return s;
        }
        function store(s:Socket):Int {
            var id = nextId++;
            sockets.set(id, s);
            return id;
        }
        function safe(f:Void->Dynamic, fallback:Dynamic):Dynamic {
            socketError = "";
            try { return f(); } catch (e:Dynamic) { socketError = Std.string(e); return fallback; }
        }
        function open(host:String, port:Int, server:Bool):Int {
            var s = new Socket();
            try {
                s.setTimeout(10.0);
                if (server) { s.bind(new Host(host), port); s.listen(32); }
                else s.connect(new Host(host), port);
                return store(s);
            } catch (e:Dynamic) { try { s.close(); } catch (_:Dynamic) {} throw e; }
        }
        vm.addNative("std_socket_connect", a -> safe(() -> open(a[0], a[1], false), -1));
        vm.addNative("std_socket_tls", a -> safe(() -> {
            var host:String = a[0];
            var port:Int = a[1];
            var s = new sys.ssl.Socket();
            try {
                s.verifyCert = true;
                s.setHostname(host);
                s.setTimeout(10.0);
                s.connect(new Host(host), port);
                s.handshake();
                return store(s);
            } catch (e:Dynamic) { try { s.close(); } catch (_:Dynamic) {} throw e; }
        }, -1));
        vm.addNative("std_socket_listen", a -> safe(() -> open(a[0], a[1], true), -1));
        vm.addNative("std_socket_accept", a -> safe(() -> {
            var s = lookup(a[0]).accept();
            try { s.setTimeout(10.0); return store(s); } catch (e:Dynamic) { try { s.close(); } catch (_:Dynamic) {} throw e; }
        }, -1));
        vm.addNative("std_socket_send", a -> safe(() -> { var s = lookup(a[0]); s.output.writeString(a[1]); s.output.flush(); return true; }, false));
        vm.addNative("std_socket_sendline", a -> safe(() -> { var s = lookup(a[0]); s.output.writeString(a[1] + "\n"); s.output.flush(); return true; }, false));
        vm.addNative("std_socket_receive", a -> safe(() -> {
            var count:Int = a[1];
            if (count < 1 || count > 1048576) throw "Receive size must be 1..1048576 bytes";
            return lookup(a[0]).input.readString(count);
        }, ""));
        vm.addNative("std_socket_sendbytes", a -> safe(() -> {
            var data:Array<Dynamic> = cast a[1];
            if (data.length > 1048590) throw "Send size exceeds limit";
            var bytes = haxe.io.Bytes.alloc(data.length);
            for (i in 0...data.length) {
                var v:Dynamic = data[i];
                if (!Std.isOfType(v, Int) || v < 0 || v > 255) throw "Invalid byte";
                bytes.set(i, v);
            }
            var s = lookup(a[0]);
            s.output.writeFullBytes(bytes, 0, bytes.length);
            s.output.flush();
            return true;
        }, false));
        vm.addNative("std_socket_receivebytes", a -> safe(() -> {
            var count:Int = a[1];
            if (count < 0 || count > 1048576) throw "Invalid receive size";
            var bytes = lookup(a[0]).input.read(count);
            var result:Array<Dynamic> = [];
            for (i in 0...bytes.length) result.push(bytes.get(i));
            return result;
        }, []));
        // A short read preserves partial frames in the Epsilon layer.
        vm.addNative("std_socket_pollbytes", a -> safe(() -> {
            var s = lookup(a[0]);
            var bytes = haxe.io.Bytes.alloc(4096);
            var result:Array<Dynamic> = [];
            try {
                var count = s.input.readBytes(bytes, 0, bytes.length);
                if (count == 0) throw "Peer closed connection";
                for (i in 0...count) result.push(bytes.get(i));
            } catch (e:Dynamic) {
                var msg = Std.string(e).toLowerCase();
                if (e != haxe.io.Error.Blocked && msg.indexOf("timeout") < 0 && msg.indexOf("timed out") < 0 && msg != "blocking") throw e;
            }
            return result;
        }, []));
        vm.addNative("std_network_now", a -> Sys.time());
        vm.addNative("std_network_utf8_encode", a -> {
            var b = haxe.io.Bytes.ofString(a[0]);
            var result:Array<Dynamic> = [];
            for (i in 0...b.length) result.push(b.get(i));
            return result;
        });
        vm.addNative("std_network_utf8_decode", a -> {
            var data:Array<Dynamic> = cast a[0];
            var b = haxe.io.Bytes.alloc(data.length);
            for (i in 0...data.length) b.set(i, data[i]);
            return b.toString();
        });
        vm.addNative("std_socket_line", a -> safe(() -> lookup(a[0]).input.readLine(), ""));
        vm.addNative("std_socket_timeout", a -> safe(() -> { if (a[1] <= 0) throw "Timeout must be positive"; lookup(a[0]).setTimeout(a[1]); return true; }, false));
        vm.addNative("std_socket_close", a -> safe(() -> { var id:Int = a[0]; var s = lookup(id); sockets.remove(id); s.close(); return true; }, false));
        vm.addNative("std_socket_error", a -> socketError);
    }
}
