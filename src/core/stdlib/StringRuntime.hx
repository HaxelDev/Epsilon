package core.stdlib;

import core.VM;

class StringRuntime {
    public static function register(vm:VM):Void {
        // String functions
        vm.addNative("std_str_trim", (args) -> {
            var s = Std.string(args[0]);
            return StringTools.trim(s);
        });
        vm.addNative("std_str_length", (args) -> {
            var s = Std.string(args[0]);
            return s.length;
        });
        vm.addNative("std_str_toUpperCase", (args) -> {
            var s = Std.string(args[0]);
            return s.toUpperCase();
        });
        vm.addNative("std_str_toLowerCase", (args) -> {
            var s = Std.string(args[0]);
            return s.toLowerCase();
        });
        vm.addNative("std_str_charAt", (args) -> {
            var s = Std.string(args[0]);
            var idx = Std.parseInt(Std.string(args[1]));
            if (idx < 0 || idx >= s.length) return "";
            return s.charAt(idx);
        });
        vm.addNative("std_str_substring", (args) -> {
            var s = Std.string(args[0]);
            var start = Std.parseInt(Std.string(args[1]));
            var end = Std.parseInt(Std.string(args[2]));
            return s.substring(start, end);
        });
        vm.addNative("std_str_indexOf", (args) -> {
            var s = Std.string(args[0]);
            var search = Std.string(args[1]);
            return s.indexOf(search);
        });
        vm.addNative("std_str_split", (args) -> {
            var s = Std.string(args[0]);
            var sep = Std.string(args[1]);
            return s.split(sep);
        });
        vm.addNative("std_str_replace", (args) -> {
            var s = Std.string(args[0]);
            var search = Std.string(args[1]);
            var replace = Std.string(args[2]);
            return StringTools.replace(s, search, replace);
        });
    }
}
