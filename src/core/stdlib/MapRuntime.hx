package core.stdlib;

import core.VM;
import core.EpsilonMap;

class MapRuntime {
    public static function register(vm:VM):Void {
        for (method in ["get","set","has","remove","keys","values","size","clear"]) {
            var m = method;
            vm.addNative("std_map_"+m, function(args) {
                var map:EpsilonMap = cast args[0];
                return map.invoke(m,args.slice(1));
            });
        }
    }
}
