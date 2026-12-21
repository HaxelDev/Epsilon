package core.stdlib;

import core.VM;
import core.DllLoader;

class DllRuntime {
    public static function register(vm:VM):Void {
        vm.addNative("std_dll_call", (args) -> {
            return DllLoader.call(
                Std.string(args[0]),
                Std.string(args[1]),
                Std.string(args[2]),
                cast args[3]
            );
        });

    }
}
