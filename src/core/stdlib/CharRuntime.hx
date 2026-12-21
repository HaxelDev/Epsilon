package core.stdlib;

import core.VM;

class CharRuntime {
    public static function register(vm:VM):Void {
        vm.addNative("std_char_code_at", (args) -> {
            var value = Std.string(args[0]);
            var index:Int = cast args[1];
            if (index < 0 || index >= value.length) return -1;
            var code = value.charCodeAt(index);
            return code == null ? -1 : code;
        });
        vm.addNative("std_char_from_code", (args) -> {
            var code:Int = cast args[0];
            if (code < 0 || code > 255) return "";
            return String.fromCharCode(code);
        });
    }
}
