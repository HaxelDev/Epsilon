package core.packages;

/**
 * Only emit terminal escape sequences when the output really is a terminal.
 * hxcpp on Windows enables virtual-terminal processing when available.
 * Other Haxe targets use conservative, plain-text output.
 */
#if cpp
@:cppFileCode('
#if defined(_WIN32)
#include <windows.h>
#else
#include <unistd.h>
#include <sys/ioctl.h>
#include <cstdio>
#endif

static bool epsilonEpmIsTerminal(bool errorOutput) {
#if defined(_WIN32)
    HANDLE handle = GetStdHandle(errorOutput ? STD_ERROR_HANDLE : STD_OUTPUT_HANDLE);
    DWORD mode = 0;
    return handle != NULL && handle != INVALID_HANDLE_VALUE && GetConsoleMode(handle, &mode) != 0;
#else
    return isatty(fileno(errorOutput ? stderr : stdout)) != 0;
#endif
}

static int epsilonEpmColumns() {
#if defined(_WIN32)
    CONSOLE_SCREEN_BUFFER_INFO info;
    HANDLE handle = GetStdHandle(STD_OUTPUT_HANDLE);
    if (handle != NULL && handle != INVALID_HANDLE_VALUE && GetConsoleScreenBufferInfo(handle, &info))
        return info.srWindow.Right - info.srWindow.Left + 1;
#else
    struct winsize size;
    if (ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0 && size.ws_col > 0) return size.ws_col;
#endif
    return 80;
}

static bool epsilonEpmEnableAnsi(bool errorOutput) {
#if defined(_WIN32)
    HANDLE handle = GetStdHandle(errorOutput ? STD_ERROR_HANDLE : STD_OUTPUT_HANDLE);
    DWORD mode = 0;
    if (handle == NULL || handle == INVALID_HANDLE_VALUE || !GetConsoleMode(handle, &mode)) return false;
    // Values also work with older Windows SDK headers.
    const DWORD desired = mode | 0x0001u | 0x0004u;
    return desired == mode || SetConsoleMode(handle, desired) != 0;
#else
    return epsilonEpmIsTerminal(errorOutput);
#endif
}
')
#end
class PackageConsole {
    static var stdoutTerminal:Null<Bool> = null;
    static var stdoutColor:Null<Bool> = null;
    static var stderrColor:Null<Bool> = null;

    #if cpp
    @:functionCode('return epsilonEpmIsTerminal(errorOutput);')
    #end
    static function nativeTerminal(errorOutput:Bool):Bool {
        return false;
    }

    #if cpp
    @:functionCode('return epsilonEpmEnableAnsi(errorOutput);')
    #end
    static function nativeAnsi(errorOutput:Bool):Bool {
        return false;
    }

    #if cpp
    @:functionCode('return epsilonEpmColumns();')
    #end
    public static function columns():Int {
        return 80;
    }

    public static function interactive():Bool {
        if (stdoutTerminal == null)
            stdoutTerminal = Sys.getEnv("TERM") != "dumb" && nativeTerminal(false);
        return stdoutTerminal == true;
    }

    public static function live():Bool {
        return interactive() && Sys.getEnv("EPM_PROGRESS") != "0";
    }

    public static function color(errorOutput:Bool = false):Bool {
        if (Sys.getEnv("NO_COLOR") != null || Sys.getEnv("EPM_COLOR") == "0" || Sys.getEnv("TERM") == "dumb")
            return false;
        if (errorOutput) {
            if (stderrColor == null) stderrColor = nativeAnsi(true);
            return stderrColor == true;
        }
        if (stdoutColor == null) stdoutColor = nativeAnsi(false);
        return stdoutColor == true;
    }

    public static function paint(text:String, code:String, errorOutput:Bool = false):String {
        return color(errorOutput) ? "\x1b[" + code + "m" + text + "\x1b[0m" : text;
    }
}
