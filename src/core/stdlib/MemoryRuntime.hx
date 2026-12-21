package core.stdlib;

import core.VM;
import core.RuntimeMemory;

class MemoryRuntime {
    public static function register(vm:VM):Void {
        vm.addNative("std_memory_supported", (_) -> RuntimeMemory.supported());
        vm.addNative("std_memory_used", (_) -> RuntimeMemory.usedBytes());
        vm.addNative("std_memory_live", (_) -> RuntimeMemory.liveBytes());
        vm.addNative("std_memory_reserved", (_) -> RuntimeMemory.reservedBytes());
        vm.addNative("std_memory_collect", (_) -> vm.collectMemory());
        vm.addNative("std_memory_trim", (_) -> vm.trimRuntimeCaches());
        vm.addNative("std_memory_stats", (_) -> haxe.Json.stringify(vm.memorySnapshot()));
    }
}
