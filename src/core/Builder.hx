package core;

import sys.io.File;
import haxe.io.BytesOutput;

class Builder {
    public static function bundle(vmRunnerPath:String, bytecode:ByteCode, outputPath:String) {
        if (!sys.FileSystem.exists(vmRunnerPath)) {
            // chcialem jakis tuff error zrobic ale chuja pisac mi sie nie chce
        }

        var runnerBytes = File.getBytes(vmRunnerPath);

        var appBytes = bytecode.encode();

        var out = sys.io.File.write(outputPath, true);
        out.write(runnerBytes);
        out.write(appBytes);

        out.writeInt32(appBytes.length); 
        
        out.close();
    }
}
