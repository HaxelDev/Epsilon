package core.stdlib;

import core.VM;

class ConvertRuntime {
    public static function register(vm:VM):Void {
        // Convert functions
        vm.addNative("std_convert_to_str", (args) -> {
            return Std.string(args[0]);
        });
        vm.addNative("std_convert_to_int", (args) -> {
            return Std.parseInt(args[0]);
        });
        vm.addNative("std_convert_to_float", (args) -> {
            return Std.parseFloat(args[0]);
        });
        vm.addNative("std_convert_to_bool", (args) -> {
            var val = args[0];
            var res:Bool = false;

            if (val is Bool) res = cast val;
            else if (val is Int) res = (cast val) != 0;
            else if (val is Float) res = (cast val) != 0.0;
            else if (val is String) res = (cast val).length > 0;
            else res = val != null;

            return (res : Dynamic);
        });

    }
}
