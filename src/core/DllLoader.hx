package core;

#if cpp
private typedef ResolvedDllPaths = {
    var paths:haxe.ds.StringMap<String>;
    var count:Int;
}
#end

#if cpp
@:cppFileCode('
#if defined(_WIN32)

#include <windows.h>
#include <oleauto.h>
#include <cstdint>
#include <cstdio>
#include <cmath>
#include <string>
#include <unordered_map>
#include <vector>
#include <array>
#include <memory>
#include <mutex>

#pragma comment(lib, "OleAut32.lib")

// Modules stay loaded for the life of the process, as before. Only the
// first call for a new plan needs this synchronized module lookup.
static HMODULE epsilonLoadDll(const char* path) {
    static std::unordered_map<std::string, HMODULE> loaded;
    static std::mutex mutex;
    const std::string key(path);
    {
        std::lock_guard<std::mutex> guard(mutex);
        auto existing=loaded.find(key);
        if (existing!=loaded.end()) return existing->second;
    }
    // Haxe supplies UTF-8 paths, even on Windows. Do not lose characters
    // through the process ANSI codepage. Absolute package DLLs resolve
    // their sibling dependencies without changing the process-wide DLL path.
    int length=MultiByteToWideChar(CP_UTF8,MB_ERR_INVALID_CHARS,path,-1,nullptr,0);
    if (length<=0) {
        std::fprintf(stderr,"[FFI ERROR] Invalid UTF-8 DLL path: %s\\n",path);
        return NULL;
    }
    std::wstring wide(static_cast<size_t>(length),wchar_t(0));
    if (MultiByteToWideChar(CP_UTF8,MB_ERR_INVALID_CHARS,path,-1,&wide[0],length)!=length)
        return NULL;
    const bool absolute=(key.size()>=2 && key[1]==58) ||
        (key.size()>=2 && (key[0]==92 || key[0]==47) && (key[1]==92 || key[1]==47));
    HMODULE handle=absolute
        ? LoadLibraryExW(wide.c_str(),NULL,LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR|LOAD_LIBRARY_SEARCH_DEFAULT_DIRS)
        : LoadLibraryW(wide.c_str());
    if (!handle) {
        std::printf("[FFI ERROR] Cannot load DLL: %s (error: %lu)\\n",path,
            static_cast<unsigned long>(GetLastError()));
        return NULL;
    }
    HMODULE selected;
    bool duplicate;
    {
        std::lock_guard<std::mutex> guard(mutex);
        auto inserted=loaded.emplace(key,handle);
        selected=inserted.first->second;
        duplicate=!inserted.second;
    }
    if (duplicate) FreeLibrary(handle);
    return selected;
}

enum class EpsilonFfiKind {
    Invalid, Void, I4, UI4, I1, UI1, I2, UI2, Bool, R4, R8, Ptr, Str
};

static EpsilonFfiKind epsilonFfiKind(const std::string& type) {
    if (type=="void") return EpsilonFfiKind::Void;
    if (type=="int" || type=="int32") return EpsilonFfiKind::I4;
    if (type=="uint" || type=="uint32") return EpsilonFfiKind::UI4;
    if (type=="int8") return EpsilonFfiKind::I1;
    if (type=="uint8") return EpsilonFfiKind::UI1;
    if (type=="int16") return EpsilonFfiKind::I2;
    if (type=="uint16") return EpsilonFfiKind::UI2;
    if (type=="bool") return EpsilonFfiKind::Bool;
    if (type=="float") return EpsilonFfiKind::R4;
    if (type=="double") return EpsilonFfiKind::R8;
    if (type=="ptr") return EpsilonFfiKind::Ptr;
    if (type=="str") return EpsilonFfiKind::Str;
    return EpsilonFfiKind::Invalid;
}

static VARTYPE epsilonVariantType(EpsilonFfiKind type) {
    switch (type) {
        case EpsilonFfiKind::Void: return VT_EMPTY;
        case EpsilonFfiKind::I4: return VT_I4;
        case EpsilonFfiKind::UI4: return VT_UI4;
        case EpsilonFfiKind::I1: return VT_I1;
        case EpsilonFfiKind::UI1: case EpsilonFfiKind::Bool: return VT_UI1;
        case EpsilonFfiKind::I2: return VT_I2;
        case EpsilonFfiKind::UI2: return VT_UI2;
        case EpsilonFfiKind::R4: return VT_R4;
        case EpsilonFfiKind::R8: return VT_R8;
        case EpsilonFfiKind::Ptr: case EpsilonFfiKind::Str:
#if defined(_WIN64)
            return VT_UI8;
#else
            return VT_UI4;
#endif
        default: return VT_EMPTY;
    }
}

struct EpsilonCallKey {
    std::string library,symbol,signature;
    bool operator==(const EpsilonCallKey& other) const {
        return library==other.library && symbol==other.symbol && signature==other.signature;
    }
};

struct EpsilonCallHash {
    size_t operator()(const EpsilonCallKey& key) const {
        std::hash<std::string> hash;
        size_t h=hash(key.library);
        h^=hash(key.symbol)+0x9e3779b9u+(h<<6)+(h>>2);
        h^=hash(key.signature)+0x9e3779b9u+(h<<6)+(h>>2);
        return h;
    }
};

struct EpsilonCallPlan {
    CALLCONV convention=CC_CDECL;
    EpsilonFfiKind resultKind=EpsilonFfiKind::Invalid;
    VARTYPE returnType=VT_EMPTY;
    std::vector<EpsilonFfiKind> parameters;
    std::vector<VARTYPE> argumentTypes;
    FARPROC proc=NULL;
};

static std::string epsilonTrim(const std::string& s) {
    size_t begin=s.find_first_not_of(" \\t");
    if (begin==std::string::npos) return std::string();
    return s.substr(begin,s.find_last_not_of(" \\t")-begin+1);
}

// Successful plans are immutable and thread-local. Keying by all three
// operands keeps different DLLs, symbols and ABIs independent. Do not
// negative-cache a DLL or symbol that could become available later.
static std::shared_ptr<const EpsilonCallPlan> epsilonFindPlan(const EpsilonCallKey& key,int argc) {
    static thread_local std::unordered_map<EpsilonCallKey,
        std::shared_ptr<const EpsilonCallPlan>,EpsilonCallHash> plans;
    auto cached=plans.find(key);
    if (cached!=plans.end()) return cached->second;

    auto plan=std::make_shared<EpsilonCallPlan>();
    std::string spec=key.signature;
    if (spec.compare(0,8,"stdcall ")==0) {
        plan->convention=CC_STDCALL; spec.erase(0,8);
    } else if (spec.compare(0,6,"cdecl ")==0) {
        spec.erase(0,6);
    }

    size_t open=spec.find(40),close=spec.rfind(41);
    if (open==std::string::npos || close==std::string::npos ||
        close!=spec.size()-1 || close<open) {
        std::printf("[FFI ERROR] Invalid signature: %s\\n",key.signature.c_str());
        return nullptr;
    }
    std::string resultType=epsilonTrim(spec.substr(0,open));
    plan->resultKind=epsilonFfiKind(resultType);
    if (plan->resultKind==EpsilonFfiKind::Invalid ||
        plan->resultKind==EpsilonFfiKind::Ptr || plan->resultKind==EpsilonFfiKind::Str) {
        std::printf("[FFI ERROR] Unsupported return type: %s\\n",resultType.c_str());
        return nullptr;
    }
    plan->returnType=epsilonVariantType(plan->resultKind);

    std::string list=spec.substr(open+1,close-open-1);
    if (!epsilonTrim(list).empty()) {
        size_t start=0;
        while (start<=list.size()) {
            size_t comma=list.find(44,start);
            size_t end=comma==std::string::npos ? list.size() : comma;
            std::string type=epsilonTrim(list.substr(start,end-start));
            EpsilonFfiKind kind=epsilonFfiKind(type);
            if (kind==EpsilonFfiKind::Invalid || kind==EpsilonFfiKind::Void) {
                std::printf("[FFI ERROR] Unsupported argument type: %s at argument %zu\\n",
                    type.c_str(),plan->parameters.size());
                return nullptr;
            }
            plan->parameters.push_back(kind);
            plan->argumentTypes.push_back(epsilonVariantType(kind));
            if (comma==std::string::npos) break;
            start=comma+1;
        }
    }

    if (plan->parameters.size()!=static_cast<size_t>(argc)) {
        std::printf("[FFI ERROR] Invalid argument count for %s: expected %zu, got %d\\n",
            key.symbol.c_str(),plan->parameters.size(),argc);
        return nullptr;
    }
    HMODULE library=epsilonLoadDll(key.library.c_str());
    if (!library) return nullptr;
    plan->proc=GetProcAddress(library,key.symbol.c_str());
    if (!plan->proc) {
        std::printf("[FFI ERROR] Symbol not found: %s in %s\\n",
            key.symbol.c_str(),key.library.c_str());
        return nullptr;
    }
    // A bounded cache protects long-running programs using changing signatures.
    if (plans.size()<1024) plans.emplace(key,plan);
    return plan;
}

#elif defined(__linux__) || defined(__APPLE__)

#include <dlfcn.h>
#if defined(__has_include)
# if __has_include(<ffi.h>)
#  include <ffi.h>
# elif __has_include(<ffi/ffi.h>)
#  include <ffi/ffi.h>
# else
#  error "Install the libffi development headers"
# endif
#else
# include <ffi.h>
#endif
#include <cstdint>
#include <cstdio>
#include <cmath>
#include <string>
#include <unordered_map>
#include <vector>
#include <array>
#include <memory>
#include <mutex>

// Keep Linux/macOS modules resident, matching the Windows lifetime.
static void* epsilonLoadPosix(const char* path) {
    static std::unordered_map<std::string,void*> loaded;
    static std::mutex mutex;
    const std::string key(path);
    {
        std::lock_guard<std::mutex> guard(mutex);
        auto it=loaded.find(key);
        if (it!=loaded.end()) return it->second;
    }
    void* handle=dlopen(path,RTLD_NOW|RTLD_LOCAL);
    if (!handle) {
        const char* error=dlerror();
        std::fprintf(stderr,"[FFI ERROR] Cannot load library: %s (%s)\\n",path,error?error:"unknown");
        return nullptr;
    }
    void* selected;
    bool duplicate;
    {
        std::lock_guard<std::mutex> guard(mutex);
        auto inserted=loaded.emplace(key,handle);
        selected=inserted.first->second;
        duplicate=!inserted.second;
    }
    if (duplicate) dlclose(handle);
    return selected;
}

enum class EpsilonFfiKind {
    Invalid, Void, I4, UI4, I1, UI1, I2, UI2, Bool, R4, R8, Ptr, Str
};

static EpsilonFfiKind epsilonFfiKind(const std::string& type) {
    if (type=="void") return EpsilonFfiKind::Void;
    if (type=="int" || type=="int32") return EpsilonFfiKind::I4;
    if (type=="uint" || type=="uint32") return EpsilonFfiKind::UI4;
    if (type=="int8") return EpsilonFfiKind::I1;
    if (type=="uint8") return EpsilonFfiKind::UI1;
    if (type=="int16") return EpsilonFfiKind::I2;
    if (type=="uint16") return EpsilonFfiKind::UI2;
    if (type=="bool") return EpsilonFfiKind::Bool;
    if (type=="float") return EpsilonFfiKind::R4;
    if (type=="double") return EpsilonFfiKind::R8;
    if (type=="ptr") return EpsilonFfiKind::Ptr;
    if (type=="str") return EpsilonFfiKind::Str;
    return EpsilonFfiKind::Invalid;
}

struct EpsilonCallKey {
    std::string library,symbol,signature;
    bool operator==(const EpsilonCallKey& other) const {
        return library==other.library && symbol==other.symbol && signature==other.signature;
    }
};

struct EpsilonCallHash {
    size_t operator()(const EpsilonCallKey& key) const {
        std::hash<std::string> hash;
        size_t h=hash(key.library);
        h^=hash(key.symbol)+0x9e3779b9u+(h<<6)+(h>>2);
        h^=hash(key.signature)+0x9e3779b9u+(h<<6)+(h>>2);
        return h;
    }
};

static std::string epsilonTrim(const std::string& s) {
    size_t begin=s.find_first_not_of(" \\t");
    if (begin==std::string::npos) return std::string();
    return s.substr(begin,s.find_last_not_of(" \\t")-begin+1);
}

static ffi_type* epsilonPosixType(EpsilonFfiKind kind) {
    switch (kind) {
        case EpsilonFfiKind::Void: return &ffi_type_void;
        case EpsilonFfiKind::I4: return &ffi_type_sint32;
        case EpsilonFfiKind::UI4: return &ffi_type_uint32;
        case EpsilonFfiKind::I1: return &ffi_type_sint8;
        case EpsilonFfiKind::UI1: case EpsilonFfiKind::Bool: return &ffi_type_uint8;
        case EpsilonFfiKind::I2: return &ffi_type_sint16;
        case EpsilonFfiKind::UI2: return &ffi_type_uint16;
        case EpsilonFfiKind::R4: return &ffi_type_float;
        case EpsilonFfiKind::R8: return &ffi_type_double;
        case EpsilonFfiKind::Ptr: case EpsilonFfiKind::Str: return &ffi_type_pointer;
        default: return nullptr;
    }
}

struct EpsilonPosixPlan {
    ffi_cif cif;
    EpsilonFfiKind resultKind=EpsilonFfiKind::Invalid;
    std::vector<EpsilonFfiKind> parameters;
    std::vector<ffi_type*> argumentTypes;
    void* proc=nullptr;
};

static std::shared_ptr<EpsilonPosixPlan> epsilonFindPosixPlan(const EpsilonCallKey& key,int argc) {
    static thread_local std::unordered_map<EpsilonCallKey,std::shared_ptr<EpsilonPosixPlan>,EpsilonCallHash> plans;
    auto cached=plans.find(key);
    if (cached!=plans.end()) return cached->second;
    auto plan=std::make_shared<EpsilonPosixPlan>();
    std::string spec=key.signature;
    if (spec.compare(0,8,"stdcall ")==0) {
        std::fprintf(stderr,"[FFI ERROR] stdcall is Windows-only: %s\\n",key.symbol.c_str());
        return nullptr;
    }
    if (spec.compare(0,6,"cdecl ")==0) spec.erase(0,6);
    size_t open=spec.find(40),close=spec.rfind(41);
    if (open==std::string::npos || close==std::string::npos || close!=spec.size()-1 || close<open) {
        std::fprintf(stderr,"[FFI ERROR] Invalid signature: %s\\n",key.signature.c_str());
        return nullptr;
    }
    auto resultType=epsilonTrim(spec.substr(0,open));
    plan->resultKind=epsilonFfiKind(resultType);
    // Keep the existing public FFI return-value contract (no raw pointer/string returns).
    if (plan->resultKind==EpsilonFfiKind::Invalid || plan->resultKind==EpsilonFfiKind::Ptr ||
        plan->resultKind==EpsilonFfiKind::Str) {
        std::fprintf(stderr,"[FFI ERROR] Unsupported return type: %s\\n",resultType.c_str());
        return nullptr;
    }
    std::string list=spec.substr(open+1,close-open-1);
    if (!epsilonTrim(list).empty()) {
        size_t start=0;
        while (start<=list.size()) {
            size_t comma=list.find(44,start);
            size_t end=comma==std::string::npos?list.size():comma;
            auto type=epsilonTrim(list.substr(start,end-start));
            auto kind=epsilonFfiKind(type);
            if (kind==EpsilonFfiKind::Invalid || kind==EpsilonFfiKind::Void) {
                std::fprintf(stderr,"[FFI ERROR] Unsupported argument type: %s\\n",type.c_str());
                return nullptr;
            }
            plan->parameters.push_back(kind);
            plan->argumentTypes.push_back(epsilonPosixType(kind));
            if (comma==std::string::npos) break;
            start=comma+1;
        }
    }
    if (plan->parameters.size()!=static_cast<size_t>(argc)) {
        std::fprintf(stderr,"[FFI ERROR] Invalid argument count for %s\\n",key.symbol.c_str());
        return nullptr;
    }
    if (ffi_prep_cif(&plan->cif,FFI_DEFAULT_ABI,static_cast<unsigned>(argc),
        epsilonPosixType(plan->resultKind),plan->argumentTypes.empty()?nullptr:plan->argumentTypes.data())!=FFI_OK) {
        std::fprintf(stderr,"[FFI ERROR] Cannot prepare native ABI: %s\\n",key.symbol.c_str());
        return nullptr;
    }
    auto handle=epsilonLoadPosix(key.library.c_str());
    if (!handle) return nullptr;
    dlerror();
    plan->proc=dlsym(handle,key.symbol.c_str());
    if (!plan->proc || dlerror()) {
        std::fprintf(stderr,"[FFI ERROR] Symbol not found: %s in %s\\n",key.symbol.c_str(),key.library.c_str());
        return nullptr;
    }
    if (plans.size()<1024) plans.emplace(key,plan);
    return plan;
}

// libffi may promote small integer results into an ffi_arg-sized slot.
union EpsilonPosixValue {
    ffi_arg integral;
    int32_t i4;
    uint32_t ui4;
    int8_t i1;
    uint8_t ui1;
    int16_t i2;
    uint16_t ui2;
    float r4;
    double r8;
    void* pointer;
};

#endif
')
#end
#if (cpp && linux)
@:buildXml('<target id="haxe"><lib name="-lffi"/><lib name="-ldl"/></target>')
#elseif (cpp && mac)
@:buildXml('<target id="haxe"><lib name="-lffi"/></target>')
#end
@:access(core.PackageManager)
class DllLoader {
    #if cpp
    // Each thread resolves a package path once, not once per call. Native
    // libraries and project directories are fixed for the process lifetime.
    static var pathCaches = new sys.thread.Tls<ResolvedDllPaths>();
    #end

    static function resolveLibrary(path:String):String {
        #if cpp
        var cache=pathCaches.value;
        if (cache==null) {
            cache={paths:new haxe.ds.StringMap<String>(),count:0};
            pathCaches.value=cache;
        }
        var previous=cache.paths.get(path);
        if (previous!=null) return previous;
        #end
        var resolved=NativeLibrary.resolve(path);
        #if cpp
        // Only cache successful resolution of actual files. System loader names
        // can be handled by the native module cache instead.
        if (cache.count<1024 && (StringTools.startsWith(path,"package:") || sys.FileSystem.exists(resolved))) {
            cache.paths.set(path,resolved);
            cache.count++;
        }
        #end
        return resolved;
    }

    public static function call(libraryPath:String,symbol:String,signature:String,args:Array<Dynamic>):Dynamic {
        #if cpp
        return invoke(resolveLibrary(libraryPath),symbol,signature,args);
        #else
        throw "Native library loading requires the cpp target";
        #end
    }

    #if cpp
    @:functionCode('
#if defined(_WIN32)

    EpsilonCallKey key;
    key.library=libraryPath.utf8_str();
    key.symbol=symbol.utf8_str();
    key.signature=signature.utf8_str();
    auto plan=epsilonFindPlan(key,args->get_length());
    if (!plan) return null();

    const size_t count=plan->parameters.size();
    if (count!=static_cast<size_t>(args->get_length())) {
        std::printf("[FFI ERROR] Invalid argument count for %s: expected %zu, got %d\\n",
            key.symbol.c_str(),count,args->get_length());
        return null();
    }

    // Most drawing, audio and input calls have a handful of arguments.
    // Use fixed local scratch space rather than four heap vectors per call.
    constexpr size_t kInlineArgumentCapacity=12;
    std::array<VARIANTARG,kInlineArgumentCapacity> smallValues;
    std::array<VARIANTARG*,kInlineArgumentCapacity> smallPointers;
    std::array<VARTYPE,kInlineArgumentCapacity> smallTypes;
    std::array< ::String,kInlineArgumentCapacity> smallStrings;
    std::vector<VARIANTARG> largeValues;
    std::vector<VARIANTARG*> largePointers;
    std::vector<VARTYPE> largeTypes;
    std::vector< ::String> largeStrings;
    VARIANTARG* values=smallValues.data();
    VARIANTARG** valuePointers=smallPointers.data();
    VARTYPE* argumentTypes=smallTypes.data();
    ::String* stringValues=smallStrings.data();
    if (count>kInlineArgumentCapacity) {
        largeValues.resize(count);
        largePointers.resize(count);
        largeTypes.resize(count);
        largeStrings.resize(count);
        values=largeValues.data();
        valuePointers=largePointers.data();
        argumentTypes=largeTypes.data();
        stringValues=largeStrings.data();
    }

    for (size_t i=0;i<count;++i) {
        VARIANTARG& value=values[i];
        VariantInit(&value);
        valuePointers[i]=&value;
        argumentTypes[i]=value.vt=plan->argumentTypes[i];
        ::Dynamic argument=args->__get(static_cast<int>(i));
        switch (plan->parameters[i]) {
            case EpsilonFfiKind::I4:
                value.lVal=static_cast<int32_t>(static_cast<int>(argument));
                break;
            case EpsilonFfiKind::UI4: {
                double number=static_cast<double>(argument);
                if (!std::isfinite(number) || number < -2147483648.0 || number > 4294967295.0) {
                    std::printf("[FFI ERROR] Invalid uint32 value for %s at argument %zu: %.17g\\n",
                        key.symbol.c_str(),i,number);
                    return null();
                }
                value.ulVal=static_cast<uint32_t>(static_cast<int64_t>(number));
                break;
            }
            case EpsilonFfiKind::I1: value.cVal=static_cast<int8_t>(static_cast<int>(argument)); break;
            case EpsilonFfiKind::UI1: value.bVal=static_cast<uint8_t>(static_cast<int>(argument)); break;
            case EpsilonFfiKind::I2: value.iVal=static_cast<int16_t>(static_cast<int>(argument)); break;
            case EpsilonFfiKind::UI2: value.uiVal=static_cast<uint16_t>(static_cast<int>(argument)); break;
            case EpsilonFfiKind::Bool: value.bVal=static_cast<bool>(argument)?1:0; break;
            case EpsilonFfiKind::R4: value.fltVal=static_cast<float>(static_cast<double>(argument)); break;
            case EpsilonFfiKind::R8: value.dblVal=static_cast<double>(argument); break;
            case EpsilonFfiKind::Ptr: {
                double address=static_cast<double>(argument);
                const double maxAddress=sizeof(uintptr_t)==8?9007199254740991.0:4294967295.0;
                if (!std::isfinite(address) || address<0 || address>maxAddress || std::floor(address)!=address) {
                    std::printf("[FFI ERROR] Invalid pointer address for %s at argument %zu: %.17g\\n",
                        key.symbol.c_str(),i,address);
                    return null();
                }
                uintptr_t pointer=static_cast<uintptr_t>(address);
#if defined(_WIN64)
                value.ullVal=static_cast<ULONGLONG>(pointer);
#else
                value.ulVal=static_cast<ULONG>(pointer);
#endif
                break;
            }
            case EpsilonFfiKind::Str: {
                stringValues[i]=(::String)argument;
                uintptr_t pointer=reinterpret_cast<uintptr_t>(stringValues[i].utf8_str());
#if defined(_WIN64)
                value.ullVal=static_cast<ULONGLONG>(pointer);
#else
                value.ulVal=static_cast<ULONG>(pointer);
#endif
                break;
            }
            default: return null();
        }
    }

    VARIANT result;
    VariantInit(&result);
    HRESULT status=DispCallFunc(NULL,reinterpret_cast<ULONG_PTR>(plan->proc),
        plan->convention,plan->returnType,static_cast<UINT>(count),
        count==0?NULL:argumentTypes,count==0?NULL:valuePointers,&result);

    if (FAILED(status)) {
        std::printf("[FFI ERROR] Native call failed\\n"
            "  Library:   %s\\n  Symbol:    %s\\n  Signature: %s\\n  HRESULT:   0x%08lX\\n",
            key.library.c_str(),key.symbol.c_str(),key.signature.c_str(),
            static_cast<unsigned long>(status));
        return null();
    }

    switch (plan->resultKind) {
        case EpsilonFfiKind::Void: return null();
        case EpsilonFfiKind::I4: return static_cast<int>(result.lVal);
        case EpsilonFfiKind::UI4: return static_cast<double>(result.ulVal);
        case EpsilonFfiKind::I1: return static_cast<int>(static_cast<int8_t>(result.cVal));
        case EpsilonFfiKind::UI1: return static_cast<int>(result.bVal);
        case EpsilonFfiKind::I2: return static_cast<int>(static_cast<int16_t>(result.iVal));
        case EpsilonFfiKind::UI2: return static_cast<int>(result.uiVal);
        case EpsilonFfiKind::Bool: return result.bVal!=0;
        case EpsilonFfiKind::R4: return static_cast<double>(result.fltVal);
        case EpsilonFfiKind::R8: return result.dblVal;
        default: return null();
    }

#elif defined(__linux__) || defined(__APPLE__)
    EpsilonCallKey key;
    key.library=libraryPath.utf8_str();
    key.symbol=symbol.utf8_str();
    key.signature=signature.utf8_str();
    auto plan=epsilonFindPosixPlan(key,args->get_length());
    if (!plan) return null();
    const size_t count=plan->parameters.size();
    if (count!=static_cast<size_t>(args->get_length())) {
        std::fprintf(stderr,"[FFI ERROR] Invalid argument count for %s\\n",key.symbol.c_str());
        return null();
    }

    constexpr size_t kInlineArgumentCapacity=12;
    std::array<EpsilonPosixValue,kInlineArgumentCapacity> inlineValues;
    std::array<void*,kInlineArgumentCapacity> inlinePointers;
    std::array< ::String,kInlineArgumentCapacity> inlineStrings;
    std::vector<EpsilonPosixValue> largeValues;
    std::vector<void*> largePointers;
    std::vector< ::String> largeStrings;
    auto values=inlineValues.data();
    auto pointers=inlinePointers.data();
    auto strings=inlineStrings.data();
    if (count>kInlineArgumentCapacity) {
        largeValues.resize(count);
        largePointers.resize(count);
        largeStrings.resize(count);
        values=largeValues.data();
        pointers=largePointers.data();
        strings=largeStrings.data();
    }
    for (size_t i=0;i<count;++i) {
        auto& value=values[i];
        ::Dynamic argument=args->__get(static_cast<int>(i));
        switch (plan->parameters[i]) {
            case EpsilonFfiKind::I4:
                value.i4=static_cast<int32_t>(static_cast<int>(argument)); pointers[i]=&value.i4; break;
            case EpsilonFfiKind::UI4: {
                double number=static_cast<double>(argument);
                if (!std::isfinite(number) || number < -2147483648.0 || number > 4294967295.0) {
                    std::fprintf(stderr,"[FFI ERROR] Invalid uint32 value for %s\\n",key.symbol.c_str());
                    return null();
                }
                value.ui4=static_cast<uint32_t>(static_cast<int64_t>(number)); pointers[i]=&value.ui4; break;
            }
            case EpsilonFfiKind::I1: value.i1=static_cast<int8_t>(static_cast<int>(argument)); pointers[i]=&value.i1; break;
            case EpsilonFfiKind::UI1: value.ui1=static_cast<uint8_t>(static_cast<int>(argument)); pointers[i]=&value.ui1; break;
            case EpsilonFfiKind::I2: value.i2=static_cast<int16_t>(static_cast<int>(argument)); pointers[i]=&value.i2; break;
            case EpsilonFfiKind::UI2: value.ui2=static_cast<uint16_t>(static_cast<int>(argument)); pointers[i]=&value.ui2; break;
            case EpsilonFfiKind::Bool: value.ui1=static_cast<bool>(argument)?1:0; pointers[i]=&value.ui1; break;
            case EpsilonFfiKind::R4: value.r4=static_cast<float>(static_cast<double>(argument)); pointers[i]=&value.r4; break;
            case EpsilonFfiKind::R8: value.r8=static_cast<double>(argument); pointers[i]=&value.r8; break;
            case EpsilonFfiKind::Ptr: {
                double address=static_cast<double>(argument);
                const double maxAddress=sizeof(uintptr_t)==8?9007199254740991.0:4294967295.0;
                if (!std::isfinite(address) || address<0 || address>maxAddress || std::floor(address)!=address) {
                    std::fprintf(stderr,"[FFI ERROR] Invalid pointer address for %s\\n",key.symbol.c_str());
                    return null();
                }
                value.pointer=reinterpret_cast<void*>(static_cast<uintptr_t>(address)); pointers[i]=&value.pointer; break;
            }
            case EpsilonFfiKind::Str:
                strings[i]=(::String)argument;
                value.pointer=const_cast<char*>(strings[i].utf8_str()); pointers[i]=&value.pointer; break;
            default: return null();
        }
    }
    EpsilonPosixValue result={};
    ffi_call(&plan->cif,FFI_FN(plan->proc),plan->resultKind==EpsilonFfiKind::Void?nullptr:&result,count?pointers:nullptr);
    switch (plan->resultKind) {
        case EpsilonFfiKind::Void: return null();
        case EpsilonFfiKind::I4: return static_cast<int>(static_cast<int32_t>(result.integral));
        case EpsilonFfiKind::UI4: return static_cast<double>(static_cast<uint32_t>(result.integral));
        case EpsilonFfiKind::I1: return static_cast<int>(static_cast<int8_t>(result.integral));
        case EpsilonFfiKind::UI1: return static_cast<int>(static_cast<uint8_t>(result.integral));
        case EpsilonFfiKind::I2: return static_cast<int>(static_cast<int16_t>(result.integral));
        case EpsilonFfiKind::UI2: return static_cast<int>(static_cast<uint16_t>(result.integral));
        case EpsilonFfiKind::Bool: return static_cast<uint8_t>(result.integral)!=0;
        case EpsilonFfiKind::R4: return static_cast<double>(result.r4);
        case EpsilonFfiKind::R8: return result.r8;
        default: return null();
    }

#else
    return null();
#endif
')
    #end
    static function invoke(libraryPath:String,symbol:String,signature:String,args:Array<Dynamic>):Dynamic {
        return null;
    }
}
