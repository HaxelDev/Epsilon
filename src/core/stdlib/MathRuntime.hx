package core.stdlib;

import core.VM;

class MathRuntime {
    public static function register(vm:VM):Void {
        // Math functions
        vm.addNative("std_math_abs", (args) -> return Math.abs(args[0]));
        vm.addNative("std_math_sqrt", (args) -> return Math.sqrt(args[0]));
        vm.addNative("std_math_round", (args) -> return Math.round(args[0]));
        vm.addNative("std_math_floor", (args) -> return Math.floor(args[0]));
        vm.addNative("std_math_ceil", (args) -> return Math.ceil(args[0]));
        vm.addNative("std_math_min", (args) -> return Math.min(args[0], args[1]));
        vm.addNative("std_math_max", (args) -> return Math.max(args[0], args[1]));
        vm.addNative("std_math_pow", (args) -> return Math.pow(args[0], args[1]));
        vm.addNative("std_math_sin", (args) -> return Math.sin(args[0]));
        vm.addNative("std_math_cos", (args) -> return Math.cos(args[0]));
        vm.addNative("std_math_tan", (args) -> return Math.tan(args[0]));
        vm.addNative("std_math_random", (args) -> return Math.random());
        vm.addNative("std_math_random_range", (args) -> {
            var min = args[0];
            var max = args[1];
            return Math.floor(Math.random() * (max - min)) + min;
        });

    }
}
