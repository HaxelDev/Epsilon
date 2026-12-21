package core.packages;

using StringTools;

/** Permit HTTP only for the explicitly selected numeric loopback registry.
    Never accept localhost aliases, arbitrary hosts, credentials or redirects. */
class PackageUrlPolicy {
    public static function localOrigin(url:String):Null<String> {
        if (url == null || url.length > 4096) return null;
        var pattern = ~/^http:\/\/127\.0\.0\.1(?::([1-9][0-9]{0,4}))?(\/[A-Za-z0-9_.~%+\/-]*)$/;
        if (!pattern.match(url) || pattern.matched(0) != url) return null;
        var rawPort = pattern.matched(1);
        var port = (rawPort == null || rawPort.length == 0) ? 80 : Std.parseInt(rawPort);
        if (port == null || port < 1 || port > 65535) return null;
        return "http://127.0.0.1:" + Std.string(port);
    }

    public static function registryAllowed(url:String):Bool {
        return url != null && (url.startsWith("https://") || localOrigin(url) != null);
    }

    public static function archiveAllowed(url:String, registry:String):Bool {
        if (url == null) return false;
        if (url.startsWith("https://")) return true;
        var origin = localOrigin(url);
        return origin != null && origin == localOrigin(registry);
    }
}
