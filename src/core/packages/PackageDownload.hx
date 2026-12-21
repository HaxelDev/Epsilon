package core.packages;

import haxe.io.Bytes;
import haxe.io.Eof;
import haxe.Timer;
import sys.FileSystem;
import sys.io.File;
import sys.io.FileOutput;
import sys.io.Process;

using StringTools;

/**
 * HTTPS and explicit loopback registry transfers through curl. Track bytes written by EPM itself, not
 * artificial timers or curl's human-readable progress output.
 */
class PackageDownload {
    public static inline var MAX_BYTES:Int = 134217728;

    /**
     * Content-Length of the final complete successful HTTP response, or -1
     * for unknown/chunked lengths. Ignore proxy, interim and redirect headers.
     */
    public static function contentLength(headers:String):Float {
        var normalized = headers.replace("\r\n", "\n");
        var blocks = normalized.split("\n\n");
        // The last element is either empty or a partial header block.
        var result:Float = -1.0;
        for (i in 0...(blocks.length - 1)) {
            var lines = blocks[i].split("\n");
            if (lines.length == 0 || !lines[0].startsWith("HTTP/")) continue;
            var statusPattern = ~/^HTTP\/[^ ]+ +([0-9]{3})(?: |$)/;
            if (!statusPattern.match(lines[0])) continue;
            var status = Std.parseInt(statusPattern.matched(1));
            result = -1.0;
            if (status == null || status < 200 || status >= 300 || status == 204) continue;
            // HTTP CONNECT responses are not the download's response.
            if (lines[0].toLowerCase().indexOf("connection established") >= 0) continue;
            var transferEncoded = false;
            var invalid = false;
            var length:Float = -1.0;
            for (line in lines) {
                var sep = line.indexOf(":");
                if (sep < 0) continue;
                var key = line.substr(0, sep).trim().toLowerCase();
                var value = line.substr(sep + 1).trim();
                if (key == "transfer-encoding" && value.toLowerCase() != "identity")
                    transferEncoded = true;
                if (key == "content-length") {
                    if (!(~/^[0-9]+$/).match(value)) { invalid = true; continue; }
                    var n = Std.parseFloat(value);
                    if (!Math.isFinite(n) || n < 0 || (length >= 0 && n != length)) invalid = true;
                    else length = n;
                }
            }
            if (!invalid && !transferEncoded) result = length;
        }
        // Never use an earlier response's length while a new one is incomplete.
        if (blocks[blocks.length - 1].length > 0) return -1.0;
        return result;
    }

    static function readLength(path:String):Float {
        try {
            if (FileSystem.exists(path) && FileSystem.stat(path).size <= 1048576)
                return contentLength(File.getContent(path));
        } catch (_:Dynamic) {}
        return -1.0;
    }

    /** Return the final complete HTTP response status, or -1. */
    public static function responseStatus(headers:String):Int {
        var blocks = headers.replace("\r\n", "\n").split("\n\n");
        if (blocks.length < 2 || blocks[blocks.length - 1].length != 0) return -1;
        var result = -1;
        for (i in 0...(blocks.length - 1)) {
            var lines = blocks[i].split("\n");
            if (lines.length == 0) continue;
            var pattern = ~/^HTTP\/[^ ]+ +([0-9]{3})(?: |$)/;
            if (pattern.match(lines[0])) {
                var status = Std.parseInt(pattern.matched(1));
                result = status == null ? -1 : status;
            }
        }
        return result;
    }

    public static function fetch(url:String, file:String, maxBytes:Int = MAX_BYTES, showProgress:Bool = true):Void {
        if (!PackageUrlPolicy.archiveAllowed(url, Sys.getEnv("EPSILON_REGISTRY")))
            throw "Downloads require HTTPS or the selected 127.0.0.1 registry";
        if (maxBytes <= 0 || maxBytes > MAX_BYTES) throw "Invalid download size limit";
        var local = PackageUrlPolicy.localOrigin(url) != null;
        var limitError = "Download exceeds size limit (" + Std.string(maxBytes) + " bytes)";
        var headers = file + ".headers";
        var errors = file + ".curl-errors";
        var output:FileOutput = null;
        var process:Process = null;
        var exited = false;
        var progress:PackageProgress = showProgress ? new PackageProgress("Download") : null;
        var failure:Dynamic = null;
        var lastHeaderRead:Float = -100.0;
        var total:Float = -1.0;

        try {
            output = File.write(file, true);
            // -q must be first: ignore local curlrc options which could alter
            // the protocol restrictions or output destination.
            var args = ["-q", "--silent", "--show-error", "--fail", "--globoff"];
            if (local) {
                // A loopback URL is not allowed to use system proxy settings or
                // redirect to any other host. Require an actual HTTP 200 below.
                args = args.concat(["--noproxy", "*", "--proto", "=http",
                    "--proto-redir", "=http", "--max-redirs", "0"]);
            } else {
                args = args.concat(["--location", "--proto", "=https", "--proto-redir", "=https"]);
            }
            args = args.concat(["--max-time", "180", "--max-filesize", Std.string(maxBytes),
                "--dump-header", headers, "--stderr", errors, "--output", "-", "--", url]);
            process = new Process("curl", args);
            var buffer = Bytes.alloc(32768);
            var received:Float = 0.0;
            while (true) {
                var count:Int = 0;
                try {
                    count = process.stdout.readBytes(buffer, 0, buffer.length);
                } catch (_:Eof) {
                    break;
                }
                if (count <= 0) break;
                if (received + count > maxBytes) throw limitError;
                output.writeFullBytes(buffer, 0, count);
                received += count;
                var now = Timer.stamp();
                if (now - lastHeaderRead >= 0.2) {
                    lastHeaderRead = now;
                    total = readLength(headers);
                    if (total > maxBytes) throw limitError;
                    if (progress != null) progress.setTotal(total);
                }
                if (progress != null) progress.update(received);
            }

            output.close();
            output = null;
            // curl diagnostics go to its own file, preventing a full stderr pipe
            // while EPM reads the binary response from stdout.
            var code = process.exitCode();
            exited = true;
            if (code != 0) {
                var reason = switch (code) {
                    case 6: "DNS lookup failed";
                    case 7: "Connection failed";
                    case 22: "HTTP server returned an error";
                    case 28: "Download timed out";
                    case 60: "TLS certificate verification failed";
                    case 63: "Download exceeds size limit";
                    default: "Download failed";
                };
                throw reason + " (curl exit " + code + ")";
            }
            if (local) {
                if (!FileSystem.exists(headers) || FileSystem.stat(headers).size > 1048576 ||
                    responseStatus(File.getContent(headers)) != 200)
                    throw "Local registry must return HTTP 200 (redirects are disabled)";
            }
            total = readLength(headers);
            if (total >= 0 && received != total) throw "Incomplete download: response size does not match Content-Length";
            if (progress != null) {
                progress.setTotal(received);
                progress.update(received);
            }
        } catch (e:Dynamic) {
            failure = e;
        }

        if (output != null) {
            try { output.close(); } catch (_:Dynamic) {}
        }
        if (process != null) {
            if (!exited) {
                try { process.kill(); } catch (_:Dynamic) {}
                try { process.exitCode(); } catch (_:Dynamic) {}
            }
            try { process.close(); } catch (_:Dynamic) {}
        }
        // These files may contain URLs or authentication headers. Never include
        // their contents in progress output; delete them along with temp data.
        for (path in [headers, errors]) {
            if (FileSystem.exists(path)) {
                try { FileSystem.deleteFile(path); } catch (_:Dynamic) {}
            }
        }
        if (failure != null) {
            if (progress != null) progress.fail();
            throw failure;
        }
        if (progress != null) progress.finish();
    }
}
