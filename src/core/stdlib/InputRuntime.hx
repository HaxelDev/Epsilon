package core.stdlib;

import core.VM;

class InputRuntime {
    public static function register(vm:VM):Void {
        // Input functions
        vm.addNative("std_input_readline", (args) -> {
            try {
                return Sys.stdin().readLine();
            } catch (e:Dynamic) {
                return "";
            }
        });

    }
}
