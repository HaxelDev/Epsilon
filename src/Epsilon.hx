import core.VM;
import core.Builder;
import compiler.Lexer;
import compiler.Parser;
import compiler.Compiler;

class Epsilon {
    static function main() {
        var vm = new VM();

        vm.runFromSelf();

        trace("--- Kompilator startuje ---");
        
        var runnerPath = "bin/cpp/Epsilon.exe";

        var source:String = "";
        try {
            var bytes = sys.io.File.getBytes("source.epsilon");
            source = bytes.toString();
        } catch(e:Dynamic) {
            trace("Blad krytyczny ze pojebany: " + e);
            return;
        }

        try {
            var lexer = new Lexer(source);
            var tokens = lexer.scan();

            var parser = new Parser(tokens);
            var ast = parser.parse();

            var compiler = new Compiler();
            var bc = compiler.compile(ast);

            if (sys.FileSystem.exists(runnerPath)) {
                Builder.bundle(runnerPath, bc, "Program.exe");
                trace("Sukces! Stworzono Program.exe");
            }
        } catch(e:String) {
            trace("System sie rozkurwil: " + e);
        }
    }
}
