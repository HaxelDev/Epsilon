package core.jit;

// Embedded C++ backend: hxcpp compiles it automatically. No external DLL,
// assembler library or extra build path is needed.
#if cpp
@:cppFileCode('
#include <cstdint>
#include <cstring>
#include <climits>
#include <vector>
#include <map>
#include <memory>
#include <utility>
#include <algorithm>
#include <limits>

#if (defined(_M_X64) || defined(__x86_64__)) && defined(_WIN32)
#define EPSILON_JIT_SUPPORTED 1
#define EPSILON_JIT_WIN_ABI 1
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#elif defined(__x86_64__) && defined(__linux__)
#define EPSILON_JIT_SUPPORTED 1
#if defined(EPSILON_JIT_TEST_WIN_ABI)
#define EPSILON_JIT_WIN_ABI 1
#endif
#include <sys/mman.h>
#else
#define EPSILON_JIT_SUPPORTED 0
#endif

#if EPSILON_JIT_SUPPORTED
#include <immintrin.h>
#if defined(_MSC_VER)
#include <intrin.h>
#else
#include <cpuid.h>
#endif
#endif

namespace epsilon_jit {
static const int kLocals = 256;
static const int kStack = 32;
static const int kBudget = 4096;
static const int kMaxOps = 128;
static const int kMaxBlocks = 128;
static const int kMaxMemoryRegions = 8;
static const int kMaxMemoryWindow = 4096;

static bool supported() { return EPSILON_JIT_SUPPORTED != 0; }

#if EPSILON_JIT_SUPPORTED

// JIT functions touch only volatile registers and the caller-owned scratch
// buffer. There are no native calls, stack adjustments or raw input addresses.
#if defined(EPSILON_JIT_TEST_WIN_ABI) && !defined(_WIN32)
typedef int (__attribute__((ms_abi)) *Entry)(void *);
#else
typedef int (*Entry)(void *);
#endif

// Conservative, straight-line, independent elementwise array kernel.
// Node operands refer only to earlier nodes. Index locals are affine
// copies of the induction variable; they are reconstructed at commit.
struct VectorNode {
    int op, a, b;
    double literal;
};
struct VectorPlan {
    int index=-1, boundSlot=-1, dest=-1, result=-1;
    double boundLiteral=0;
    std::vector<VectorNode> nodes;
    std::vector<std::pair<int,int>> writes;
};
struct VectorSymbol {
    // 0 = numerical expression node, 1 = induction index + offset
    int kind, value;
};
static std::unique_ptr<VectorPlan> vectorPlan(const std::vector<int>& ops,
                                              const std::vector<double>& constants,
                                              int regions) {
    // Only i < end, with an invariant integer end at runtime.
    if (ops.size()<12 || ops[0]!=0x09 || ops[4]!=0x14 || ops[6]!=0x11 ||
        ops[ops.size()-2]!=0x0A) return nullptr;
    std::unique_ptr<VectorPlan> p(new VectorPlan());
    p->index=ops[1];
    bool changed[kLocals]={}, defined[kLocals]={};
    int offsets[kLocals]={};
    for (size_t j=8;j<ops.size();j+=2)
        if (ops[j]==0x08) changed[ops[j+1]]=true;
    if (ops[2]==0x09) {
        p->boundSlot=ops[3];
        if (changed[p->boundSlot]) return nullptr;
    } else if (ops[2]==0x01) p->boundLiteral=ops[3];
    else if (ops[2]==0x12) p->boundLiteral=constants[ops[3]];
    else return nullptr;
    std::vector<VectorSymbol> stack;
    auto node=[&](int op,int a,int b,double lit)->VectorSymbol {
        p->nodes.push_back({op,a,b,lit});
        return {0,static_cast<int>(p->nodes.size())-1};
    };
    bool incremented=false;
    int reads=0, arithmetic=0;
    for (size_t j=8;j+2<ops.size();j+=2) {
        int op=ops[j],arg=ops[j+1];
        switch(op) {
            case 0x01: case 0x12:
                stack.push_back(node(0x01,0,0,op==0x01?static_cast<double>(arg):constants[arg]));
                break;
            case 0x09:
                if (arg==p->index || defined[arg])
                    stack.push_back({1,offsets[arg]});
                else {
                    if (changed[arg] || p->dest>=0) return nullptr;
                    stack.push_back(node(0x09,arg,0,0));
                }
                break;
            case 0x08: {
                if (stack.empty() || stack.back().kind!=1) return nullptr;
                int off=stack.back().value; stack.pop_back();
                if (arg==p->index) {
                    if (off!=1 || incremented || p->dest<0) return nullptr;
                    incremented=true;
                }
                defined[arg]=true; offsets[arg]=off;
                break;
            }
            case 0x40:
                if (p->dest>=0 || arg<0 || arg>=regions || stack.empty() ||
                    stack.back().kind!=1 || stack.back().value!=0) return nullptr;
                stack.pop_back();
                stack.push_back(node(0x40,arg,0,0)); reads++;
                break;
            case 0x42: {
                if (p->dest>=0 || arg<0 || arg>=regions || stack.size()!=2) return nullptr;
                auto value=stack.back(); stack.pop_back();
                auto index=stack.back(); stack.pop_back();
                if (index.kind!=1 || index.value!=0 || value.kind!=0 || reads==0 ||
                    arithmetic==0 || p->nodes[value.value].op<0x02 ||
                    p->nodes[value.value].op>0x05) return nullptr;
                p->result=value.value; p->dest=arg;
                break;
            }
            case 0x02: case 0x03: case 0x04: case 0x05: {
                if (stack.size()<2) return nullptr;
                auto r=stack.back(); stack.pop_back();
                auto l=stack.back(); stack.pop_back();
                if (l.kind==1 && r.kind==0 && op==0x02 &&
                    p->nodes[r.value].op==0x01 && p->nodes[r.value].literal==1.0 &&
                    l.value==0) {
                    stack.push_back({1,1});
                } else {
                    if (p->dest>=0 || l.kind!=0 || r.kind!=0) return nullptr;
                    stack.push_back(node(op,l.value,r.value,0)); arithmetic++;
                }
                break;
            }
            case 0x23:
                if (stack.empty() || stack.back().kind!=1) return nullptr;
                stack.push_back(stack.back()); break;
            case 0x2B:
                if (stack.empty() || stack.back().kind!=1) return nullptr;
                stack.pop_back(); break;
            default: return nullptr;
        }
        if (p->nodes.size()>24) return nullptr;
    }
    if (!incremented || p->dest<0 || !stack.empty()) return nullptr;
    for (int i=0;i<kLocals;i++) if (defined[i]) p->writes.push_back({i,offsets[i]});
    // Every array/math expression must actually contribute to the store.
    // In particular, never discard an arithmetic operation that can fail.
    bool used[24]={};
    used[p->result]=true;
    for (int i=static_cast<int>(p->nodes.size())-1;i>=0;i--) {
        auto n=p->nodes[i];
        if (n.op>=0x02 && n.op<=0x05) {
            if (!used[i]) return nullptr;
            used[n.a]=used[n.b]=true;
        } else if (n.op==0x40 && !used[i]) return nullptr;
    }
    // Discard literals used only for the postfix increment after store.
    p->nodes.resize(static_cast<size_t>(p->result+1));
    return p;
}

static bool exactInt(double n) {
    return n>=static_cast<double>(INT_MIN) && n<=static_cast<double>(INT_MAX) &&
           n==static_cast<double>(static_cast<int>(n));
}
static int simdWidth() {
    // AVX2 needs hardware AVX/AVX2, OSXSAVE, and XMM/YMM state enabled.
    // x86-64 always provides SSE2; no process-wide AVX compiler flags.
    static const int width=[]()->int {
        unsigned int a=0,b=0,c=0,d=0;
#if defined(_MSC_VER)
        int reg[4]={}; __cpuid(reg,0);
        if (reg[0]<7) return 2;
        __cpuidex(reg,1,0); c=static_cast<unsigned int>(reg[2]);
        if ((c & 0x18000000u)!=0x18000000u || (_xgetbv(0)&6)!=6) return 2;
        __cpuidex(reg,7,0); b=static_cast<unsigned int>(reg[1]);
        (void)a; (void)d;
#else
        if (__get_cpuid_max(0,nullptr)<7) return 2;
        __cpuid_count(1,0,a,b,c,d);
        if ((c & 0x18000000u)!=0x18000000u) return 2;
        unsigned int lo=0,hi=0;
        __asm__ volatile ("xgetbv" : "=a"(lo),"=d"(hi) : "c"(0));
        if ((lo&6)!=6) return 2;
        __cpuid_count(7,0,a,b,c,d);
#endif
        return (b & (1u<<5)) ? 4 : 2;
    }();
    return width;
}

// Use a fixed-width interpreter of the verified expression DAG, with
// actual packed floating point intrinsics. No FMA/reassociation: results
// follow the VM operation order. Guard all exceptional/canonical cases.
#if defined(_MSC_VER)
#define EPS_AVX __declspec(noinline)
#pragma warning(push)
#pragma warning(disable:4752)
#else
#define EPS_AVX __attribute__((target("avx2,no-fma"),noinline))
#endif
#define EPS_FIN2(x) _mm_cmplt_pd(_mm_andnot_pd(_mm_set1_pd(-0.0),(x)),_mm_set1_pd(std::numeric_limits<double>::infinity()))
#define EPS_NEG2(x) (_mm_movemask_pd(x)&_mm_movemask_pd(_mm_cmpeq_pd((x),_mm_setzero_pd())))
#define EPS_EQ4(a,b) _mm256_cmp_pd((a),(b),_CMP_EQ_OQ)
#define EPS_FIN4(x) _mm256_cmp_pd(_mm256_andnot_pd(_mm256_set1_pd(-0.0),(x)),_mm256_set1_pd(std::numeric_limits<double>::infinity()),_CMP_LT_OQ)
#define EPS_NEG4(x) (_mm256_movemask_pd(x)&_mm256_movemask_pd(EPS_EQ4((x),_mm256_setzero_pd())))
static  bool packed2(const VectorPlan& p,const double* const* arrays,const double* locals,int n,double* out) {
    __m128d v[24];
    for (size_t j=0;j<p.nodes.size();j++) {
        const auto& op=p.nodes[j];
        if (op.op==0x01) v[j]=_mm_set1_pd(op.literal);
        else if (op.op==0x09) v[j]=_mm_set1_pd(locals[op.a]);
    }
    for (int i=0;i<n;i+=2) {
        int lanes=n-i<2?n-i:2;
        for (size_t j=0;j<p.nodes.size();j++) {
            const auto& op=p.nodes[j];
            if (op.op==0x01 || op.op==0x09) continue;
            if (op.op==0x40) {
                if (lanes==2) v[j]=_mm_loadu_pd(arrays[op.a]+i);
                else { double t[2]; for(int k=0;k<2;k++) t[k]=arrays[op.a][i+(k<lanes?k:lanes-1)]; v[j]=_mm_loadu_pd(t); }
            } else {
                __m128d l=v[op.a],r=v[op.b],z;
                if(op.op==0x02) z=_mm_add_pd(l,r); else if(op.op==0x03) z=_mm_sub_pd(l,r); else if(op.op==0x04) z=_mm_mul_pd(l,r); else z=_mm_div_pd(l,r);
                if (_mm_movemask_pd(EPS_FIN2(z))!=((1<<2)-1) || EPS_NEG2(z)) { (void)0; return false; }
                if (op.op!=0x05) {
                    int li=_mm_movemask_pd(_mm_cmpeq_pd(l,_mm_cvtepi32_pd(_mm_cvttpd_epi32(l)))),ri=_mm_movemask_pd(_mm_cmpeq_pd(r,_mm_cvtepi32_pd(_mm_cvttpd_epi32(r)))),zi=_mm_movemask_pd(_mm_cmpeq_pd(z,_mm_cvtepi32_pd(_mm_cvttpd_epi32(z))));
                    if ((li&ri&~zi)!=0) { (void)0; return false; }
                }
                v[j]=z;
            }
        }
        __m128d value=v[p.result],old;
        if(lanes==2) old=_mm_loadu_pd(arrays[p.dest]+i);
        else { double t[2]; for(int k=0;k<2;k++) t[k]=arrays[p.dest][i+(k<lanes?k:lanes-1)]; old=_mm_loadu_pd(t); }
        if (_mm_movemask_pd(_mm_cmpeq_pd(value,_mm_cvtepi32_pd(_mm_cvttpd_epi32(value))))!=_mm_movemask_pd(_mm_cmpeq_pd(old,_mm_cvtepi32_pd(_mm_cvttpd_epi32(old))))) { (void)0; return false; }
        if(lanes==2) _mm_storeu_pd(out+i,value); else { double t[2]; _mm_storeu_pd(t,value); for(int k=0;k<lanes;k++) out[i+k]=t[k]; }
    }
    (void)0; return true;
}

static EPS_AVX bool packed4(const VectorPlan& p,const double* const* arrays,const double* locals,int n,double* out) {
    __m256d v[24];
    for (size_t j=0;j<p.nodes.size();j++) {
        const auto& op=p.nodes[j];
        if (op.op==0x01) v[j]=_mm256_set1_pd(op.literal);
        else if (op.op==0x09) v[j]=_mm256_set1_pd(locals[op.a]);
    }
    for (int i=0;i<n;i+=4) {
        int lanes=n-i<4?n-i:4;
        for (size_t j=0;j<p.nodes.size();j++) {
            const auto& op=p.nodes[j];
            if (op.op==0x01 || op.op==0x09) continue;
            if (op.op==0x40) {
                if (lanes==4) v[j]=_mm256_loadu_pd(arrays[op.a]+i);
                else { double t[4]; for(int k=0;k<4;k++) t[k]=arrays[op.a][i+(k<lanes?k:lanes-1)]; v[j]=_mm256_loadu_pd(t); }
            } else {
                __m256d l=v[op.a],r=v[op.b],z;
                if(op.op==0x02) z=_mm256_add_pd(l,r); else if(op.op==0x03) z=_mm256_sub_pd(l,r); else if(op.op==0x04) z=_mm256_mul_pd(l,r); else z=_mm256_div_pd(l,r);
                if (_mm256_movemask_pd(EPS_FIN4(z))!=((1<<4)-1) || EPS_NEG4(z)) { _mm256_zeroupper(); return false; }
                if (op.op!=0x05) {
                    int li=_mm256_movemask_pd(EPS_EQ4(l,_mm256_cvtepi32_pd(_mm256_cvttpd_epi32(l)))),ri=_mm256_movemask_pd(EPS_EQ4(r,_mm256_cvtepi32_pd(_mm256_cvttpd_epi32(r)))),zi=_mm256_movemask_pd(EPS_EQ4(z,_mm256_cvtepi32_pd(_mm256_cvttpd_epi32(z))));
                    if ((li&ri&~zi)!=0) { _mm256_zeroupper(); return false; }
                }
                v[j]=z;
            }
        }
        __m256d value=v[p.result],old;
        if(lanes==4) old=_mm256_loadu_pd(arrays[p.dest]+i);
        else { double t[4]; for(int k=0;k<4;k++) t[k]=arrays[p.dest][i+(k<lanes?k:lanes-1)]; old=_mm256_loadu_pd(t); }
        if (_mm256_movemask_pd(EPS_EQ4(value,_mm256_cvtepi32_pd(_mm256_cvttpd_epi32(value))))!=_mm256_movemask_pd(EPS_EQ4(old,_mm256_cvtepi32_pd(_mm256_cvttpd_epi32(old))))) { _mm256_zeroupper(); return false; }
        if(lanes==4) _mm256_storeu_pd(out+i,value); else { double t[4]; _mm256_storeu_pd(t,value); for(int k=0;k<lanes;k++) out[i+k]=t[k]; }
    }
    _mm256_zeroupper(); return true;
}
#undef EPS_FIN2
#undef EPS_NEG2
#undef EPS_EQ4
#undef EPS_FIN4
#undef EPS_NEG4
#undef EPS_AVX
#if defined(_MSC_VER)
#pragma warning(pop)
#endif

// All reads use the original guarded snapshot. The single destination
// remains private until every vector packet has passed its numerical guard.
// On rejection the scalar JIT sees completely unchanged input.
static int runVector(const VectorPlan& p,double* locals,const std::vector<int>& layout,
                     std::vector<double>& data,std::vector<double>& dirty,int width) {
    double first=locals[p.index],end=p.boundSlot>=0?locals[p.boundSlot]:p.boundLiteral;
    if (!exactInt(first) || !exactInt(end) || first<0 || end<=first) return 0;
    int n=static_cast<int>(end-first>kBudget?kBudget:end-first);
    if (n<width) return 0;
    const double* arrays[kMaxMemoryRegions]={};
    int offsets[kMaxMemoryRegions]={};
    int offset=0;
    for (size_t j=0;j<layout.size();j+=2) {
        int id=static_cast<int>(j/2);
        offsets[id]=offset;
        int64_t relative=static_cast<int64_t>(first)-layout[j];
        if (relative>=0 && relative+n<=layout[j+1]) {
            arrays[id]=data.data()+offset+relative;
            offsets[id]+=static_cast<int>(relative);
        }
        offset+=layout[j+1];
    }
    if (!arrays[p.dest]) return 0;
    for (const auto& node:p.nodes) if (node.op==0x40 && !arrays[node.a]) return 0;
    std::vector<double> out(n);
    bool ok=width==4?packed4(p,arrays,locals,n,out.data()):packed2(p,arrays,locals,n,out.data());
    if (!ok) return 0;
    std::vector<double> flags(data.size(),0.0);
    for (int i=0;i<n;i++) flags[offsets[p.dest]+i]=1.0;
    dirty.swap(flags);
    std::memcpy(data.data()+offsets[p.dest],out.data(),n*sizeof(double));
    for (auto w:p.writes) locals[w.first]=first+n-1+w.second;
    return n==kBudget?1:n+2;
}

struct Block {
    void *memory;
    size_t size;
    Entry entry;
    int numericMode;
    int maxSlot;
    int memoryRegions;
    std::unique_ptr<VectorPlan> vector;
    Block() : memory(nullptr), size(0), entry(nullptr), numericMode(-1), maxSlot(-1), memoryRegions(0) {}
    ~Block() {
        if (!memory) return;
#if defined(_WIN32)
        VirtualFree(memory, 0, MEM_RELEASE);
#else
        munmap(memory, size);
#endif
    }
    Block(const Block&) = delete;
    Block& operator=(const Block&) = delete;
};

struct Emitter {
    std::vector<uint8_t> bytes;
    std::vector<size_t> overflow;
    size_t exitPatch;
    Emitter() : exitPatch(0) {}

    void b(uint8_t v) { bytes.push_back(v); }
    void i32(int32_t v) {
        uint32_t u = static_cast<uint32_t>(v);
        for (int i = 0; i < 4; ++i) b(static_cast<uint8_t>(u >> (8 * i)));
    }
    void movEax(int32_t n) { b(0xB8); i32(n); }
    // mov r32,[r10+disp32], register is eax (0) or ecx (1).
    void load(int reg, int cell) {
        b(0x41); b(0x8B); b(static_cast<uint8_t>(0x82 | (reg << 3)));
        i32(cell * 4);
    }
    // mov [r10+disp32],eax
    void store(int cell) { b(0x41); b(0x89); b(0x82); i32(cell * 4); }
    size_t jcc(uint8_t cond) {
        b(0x0F); b(cond);
        size_t pos = bytes.size(); i32(0); return pos;
    }
    void patch(size_t pos, size_t dest) {
        int32_t rel = static_cast<int32_t>(static_cast<int64_t>(dest) - static_cast<int64_t>(pos + 4));
        uint32_t u = static_cast<uint32_t>(rel);
        for (int i = 0; i < 4; ++i) bytes[pos+i] = static_cast<uint8_t>(u >> (8*i));
    }

    bool generate(const std::vector<int>& ops) {
        if (ops.empty() || (ops.size() % 2) != 0 || ops.size()/2 > kMaxOps) return false;

        // ENDBR64 for indirect branch tracking; harmless on older x86-64.
        b(0xF3); b(0x0F); b(0x1E); b(0xFA);
        // Canonical scratch pointer in r10; bounded iteration counter in r11d.
        b(0x49); b(0x89);
#if defined(EPSILON_JIT_WIN_ABI)
        b(0xCA); // mov r10,rcx (Windows x64)
#else
        b(0xFA); // mov r10,rdi (System V x64)
#endif
        b(0x41); b(0xBB); i32(kBudget);
        const size_t start = bytes.size();

        // Independent verifier at native boundary: never translate arbitrary
        // machine bytes or access a cell outside our bounded scratch buffer.
        enum Kind { Integer, Boolean };
        Kind kinds[kStack];
        int depth = 0;
        bool condition = false;
        bool backedge = false;
        for (size_t j = 0; j < ops.size(); j += 2) {
            const int op = ops[j], arg = ops[j+1];
            switch (op) {
                case 0x01: // PUSH_INT
                    if (depth == kStack) return false;
                    movEax(arg); store(kLocals + depth); kinds[depth++] = Integer;
                    break;
                case 0x09: // LOAD
                    if (arg < 0 || arg >= kLocals || depth == kStack) return false;
                    load(0,arg); store(kLocals + depth); kinds[depth++] = Integer;
                    break;
                case 0x08: // STORE
                    if (!condition || arg < 0 || arg >= kLocals || depth < 1 ||
                        kinds[depth-1] != Integer) return false;
                    load(0,kLocals + --depth); store(arg);
                    break;
                case 0x02: case 0x03: case 0x04: // ADD/SUB/MUL
                    if (depth < 2 || kinds[depth-1] != Integer || kinds[depth-2] != Integer) return false;
                    load(0,kLocals + depth-2);
                    load(1,kLocals + depth-1);
                    if (op == 0x02) { b(0x01); b(0xC8); }       // add eax,ecx
                    else if (op == 0x03) { b(0x29); b(0xC8); }  // sub eax,ecx
                    else { b(0x0F); b(0xAF); b(0xC1); }       // imul eax,ecx
                    overflow.push_back(jcc(0x80)); // jo deopt (no VM writes committed)
                    --depth;
                    store(kLocals + depth-1);
                    break;
                case 0x14: case 0x15: case 0x16: case 0x17: case 0x18: case 0x19:
                    if (depth < 2 || kinds[depth-1] != Integer || kinds[depth-2] != Integer) return false;
                    load(0,kLocals + depth-2);
                    load(1,kLocals + depth-1);
                    b(0x39); b(0xC8); // cmp eax,ecx
                    b(0x0F);
                    switch (op) {
                        case 0x14: b(0x9C); break; // setl
                        case 0x15: b(0x9F); break; // setg
                        case 0x16: b(0x9E); break; // setle
                        case 0x17: b(0x9D); break; // setge
                        case 0x18: b(0x94); break; // sete
                        default: b(0x95); break;  // setne
                    }
                    b(0xC0); // al
                    b(0x0F); b(0xB6); b(0xC0); // movzx eax,al
                    --depth;
                    kinds[depth-1] = Boolean;
                    store(kLocals + depth-1);
                    break;
                case 0x23: // DUP
                    if (depth == 0 || depth == kStack) return false;
                    load(0,kLocals + depth-1); store(kLocals + depth);
                    kinds[depth] = kinds[depth-1]; ++depth;
                    break;
                case 0x2B: // POP
                    if (depth == 0) return false;
                    --depth; break;
                case 0x11: // JMP_IF_FALSE, single loop condition to exit
                    if (arg != 0 || condition || depth != 1 || kinds[0] != Boolean) return false;
                    load(0,kLocals); b(0x85); b(0xC0); // test eax,eax
                    exitPatch = jcc(0x84);
                    depth = 0; condition = true;
                    break;
                case 0x0A: // final backedge
                    if (arg != 0 || !condition || depth != 0 || j+2 != ops.size()) return false;
                    // Decrement budget and loop. Return 1 when budget expires.
                    b(0x41); b(0xFF); b(0xCB); // dec r11d
                    patch(jcc(0x85), start);
                    movEax(1); b(0xC3);
                    backedge = true;
                    break;
                default: return false;
            }
        }
        if (!backedge) return false;

        // Normal exit: 2 + completed iterations (budget - r11d).
        patch(exitPatch, bytes.size());
        movEax(kBudget + 2);
        b(0x44); b(0x29); b(0xD8); // sub eax,r11d
        b(0xC3);

        // Guard failure: 0. Caller discards all scratch modifications.
        const size_t bailout = bytes.size();
        b(0x31); b(0xC0); b(0xC3); // xor eax,eax; ret
        for (size_t pos : overflow) patch(pos,bailout);
        return true;
    }
};

// SSE2 numeric backend. Int32 arithmetic takes the exact integer path;
// non-integral numeric operands and division use scalar double operations.
// Only volatile registers, a bounded caller-owned scratch buffer, and
// validated immediates are used. No calls from generated machine code.
static const int kResult = kLocals;
static const int kNumericStack = kLocals + 1;
// Four int32 metadata words, each in its own eight-byte scratch cell:
// base index, window length, data cell offset, dirty flag cell offset.
static const int kMemoryMeta = kNumericStack + kStack;
static const int kMemoryData = kMemoryMeta + kMaxMemoryRegions * 4;

static bool finiteNumber(double n) {
    uint64_t bits;
    std::memcpy(&bits,&n,sizeof(bits));
    return (bits & UINT64_C(0x7ff0000000000000)) != UINT64_C(0x7ff0000000000000) &&
        bits != UINT64_C(0x8000000000000000);
}

struct NumericEmitter : Emitter {
    int maxSlot = -1;
    // 0=loop, 1=void function, 2=number function, 3=boolean function.
    int mode;
    int memoryRegions;
    explicit NumericEmitter(int mode, int regions=0) : mode(mode), memoryRegions(regions) {}

    void i64(uint64_t u) {
        for (int i=0;i<8;++i) b(static_cast<uint8_t>(u >> (8*i)));
    }
    void imm64(int reg,uint64_t u) { b(0x48); b(static_cast<uint8_t>(0xB8+reg)); i64(u); }
    void loadDouble(int reg,int cell) {
        b(0xF2); b(0x41); b(0x0F); b(0x10); b(static_cast<uint8_t>(0x82 | (reg<<3))); i32(cell*8);
    }
    void saveDouble(int cell) {
        b(0xF2); b(0x41); b(0x0F); b(0x11); b(0x82); i32(cell*8);
    }
    void constant(double n) {
        uint64_t bits; std::memcpy(&bits,&n,sizeof(bits)); imm64(0,bits);
        b(0x66); b(0x48); b(0x0F); b(0x6E); b(0xC0); // movq xmm0,rax
    }
    void intToDouble() { b(0xF2); b(0x0F); b(0x2A); b(0xC0); }
    size_t jump() { b(0xE9); size_t at=bytes.size(); i32(0); return at; }
    void compareDouble(int left,int right) {
        b(0x66); b(0x0F); b(0x2E); b(static_cast<uint8_t>(0xC0|(left<<3)|right));
    }
    size_t notInt(int xmm) {
        // cvttsd2si eax,xmm; cvtsi2sd xmm2,eax; ucomisd xmm,xmm2.
        // Out of range gives INT_MIN, which can equal only the valid INT_MIN.
        b(0xF2); b(0x0F); b(0x2C); b(static_cast<uint8_t>(0xC0|xmm));
        b(0xF2); b(0x0F); b(0x2A); b(0xD0);
        compareDouble(xmm,2);
        return jcc(0x85);
    }
    void guardFinite() {
        // Reject NaNs, infinity and negative zero. VM re-executes the
        // complete batch/function, preserving exceptional IEEE behavior.
        b(0x66); b(0x48); b(0x0F); b(0x7E); b(0xC0); // movq rax,xmm0
        imm64(1,UINT64_C(0x7ff0000000000000));
        b(0x48); b(0x89); b(0xC2); // mov rdx,rax
        b(0x48); b(0x21); b(0xCA); // and rdx,rcx
        b(0x48); b(0x39); b(0xCA); // cmp rdx,rcx
        overflow.push_back(jcc(0x84));
        imm64(1,UINT64_C(0x8000000000000000));
        b(0x48); b(0x39); b(0xC8); // cmp rax,rcx
        overflow.push_back(jcc(0x84));
    }
    void math(int op) {
        size_t floatA=0,floatB=0,done=0;
        if (op!=0x05) {
            floatA=notInt(0); floatB=notInt(1);
            // Both inputs are exact Int32. Produce an Int32 result, with
            // the same overflow fallback as the original integer JIT.
            b(0xF2); b(0x0F); b(0x2C); b(0xC0); // eax,xmm0
            b(0xF2); b(0x0F); b(0x2C); b(0xC9); // ecx,xmm1
            if (op==0x02) { b(0x01); b(0xC8); }
            else if (op==0x03) { b(0x29); b(0xC8); }
            else { b(0x0F); b(0xAF); b(0xC1); }
            overflow.push_back(jcc(0x80));
            intToDouble();
            done=jump();
            patch(floatA,bytes.size()); patch(floatB,bytes.size());
        }
        b(0xF2); b(0x0F);
        b(op==0x02 ? 0x58 : op==0x03 ? 0x5C : op==0x04 ? 0x59 : 0x5E);
        b(0xC1); // addsd/subsd/mulsd/divsd xmm0,xmm1
        guardFinite();
        if (op!=0x05) patch(done,bytes.size());
    }

    // Metadata is validated and written only by runMemory, not by VM
    // bytecode. Convert the index exactly before accessing any payload.
    // eax becomes a bounded relative index, never an unchecked pointer.
    void memoryIndex(int region) {
        const int meta=kMemoryMeta+region*4;
        overflow.push_back(notInt(0));
        overflow.push_back(jcc(0x8A)); // unordered, defensive
        b(0x41); b(0x3B); b(0x82); i32(meta*8);   // cmp eax,[r10+base]
        overflow.push_back(jcc(0x8C));             // signed index < base
        b(0x41); b(0x2B); b(0x82); i32(meta*8);   // sub eax,[r10+base]
        b(0x41); b(0x3B); b(0x82); i32((meta+1)*8); // cmp eax,[r10+length]
        overflow.push_back(jcc(0x83));             // unsigned offset >= length
    }
    void memoryAddress(int cell) {
        b(0x41); b(0x03); b(0x82); i32(cell*8); // add eax,[r10+cell]
    }
    void memoryLoad() {
        b(0xF2); b(0x41); b(0x0F); b(0x10); b(0x04); b(0xC2);
        // movsd xmm0,[r10+rax*8]
    }
    void memoryStore() {
        b(0xF2); b(0x41); b(0x0F); b(0x11); b(0x04); b(0xC2);
        // movsd [r10+rax*8],xmm0
    }

    bool generateNumeric(const std::vector<int>& ops,const std::vector<double>& constants) {
        if (mode<0 || mode>3 || ops.empty() || ops.size()%2 || ops.size()/2>kMaxOps ||
            constants.size()>kMaxOps || memoryRegions<0 || memoryRegions>kMaxMemoryRegions ||
            (memoryRegions>0 && mode!=0)) return false;
        b(0xF3); b(0x0F); b(0x1E); b(0xFA);
        b(0x49); b(0x89);
#if defined(EPSILON_JIT_WIN_ABI)
        b(0xCA);
#else
        b(0xFA);
#endif
        if (mode==0) { b(0x41); b(0xBB); i32(kBudget); }
        const size_t start=bytes.size();
        enum Kind { Number, Boolean }; Kind kinds[kStack];
        int depth=0; bool condition=false, terminal=false;
        for (size_t j=0;j<ops.size();j+=2) {
            int op=ops[j],arg=ops[j+1];
            switch (op) {
                case 0x01: case 0x12:
                    if (depth>=kStack) return false;
                    if (op==0x12 && (arg<0 || static_cast<size_t>(arg)>=constants.size() ||
                        !finiteNumber(constants[arg]))) return false;
                    constant(op==0x01 ? static_cast<double>(arg) : constants[arg]);
                    saveDouble(kNumericStack+depth); kinds[depth++]=Number; break;
                case 0x09:
                    if (arg<0 || arg>=kLocals || depth>=kStack) return false;
                    if (arg>maxSlot) maxSlot=arg;
                    loadDouble(0,arg); saveDouble(kNumericStack+depth); kinds[depth++]=Number; break;
                case 0x08:
                    if ((mode==0 && !condition) || arg<0 || arg>=kLocals ||
                        depth<1 || kinds[depth-1]!=Number) return false;
                    if (arg>maxSlot) maxSlot=arg;
                    loadDouble(0,kNumericStack+--depth); saveDouble(arg); break;
                case 0x40: // MEMORY_GET, numeric index -> numeric value
                    if (!condition || arg<0 || arg>=memoryRegions ||
                        depth<1 || kinds[depth-1]!=Number) return false;
                    loadDouble(0,kNumericStack+depth-1);
                    memoryIndex(arg);
                    memoryAddress(kMemoryMeta+arg*4+2);
                    memoryLoad();
                    saveDouble(kNumericStack+depth-1); break;
                case 0x41: case 0x42: // field/array store, index/value -> empty
                    if (!condition || arg<0 || arg>=memoryRegions ||
                        depth<2 || kinds[depth-1]!=Number || kinds[depth-2]!=Number) return false;
                    loadDouble(0,kNumericStack+depth-2);
                    memoryIndex(arg);
                    b(0x89); b(0xC1); // mov ecx,eax (relative index)
                    memoryAddress(kMemoryMeta+arg*4+2);
                    if (op==0x42) {
                        // A typed host array may coerce a store. Keep the
                        // canonical numerical kind unchanged at every write.
                        b(0x89); b(0xC2); // mov edx,eax (absolute cell)
                        memoryLoad();
                        size_t oldFloat=notInt(0);
                        loadDouble(1,kNumericStack+depth-1);
                        overflow.push_back(notInt(1));
                        size_t sameInt=jump();
                        patch(oldFloat,bytes.size());
                        loadDouble(1,kNumericStack+depth-1);
                        size_t sameFloat=notInt(1);
                        overflow.push_back(jump());
                        patch(sameInt,bytes.size()); patch(sameFloat,bytes.size());
                        b(0x89); b(0xD0); // mov eax,edx
                    }
                    loadDouble(0,kNumericStack+depth-1);
                    memoryStore();
                    b(0x89); b(0xC8); // mov eax,ecx
                    memoryAddress(kMemoryMeta+arg*4+3);
                    imm64(2,UINT64_C(0x3ff0000000000000)); // rdx = 1.0 bits
                    b(0x49); b(0x89); b(0x14); b(0xC2); // mov [r10+rax*8],rdx
                    depth-=2; break;
                case 0x02: case 0x03: case 0x04: case 0x05:
                    if (depth<2 || kinds[depth-1]!=Number || kinds[depth-2]!=Number) return false;
                    loadDouble(0,kNumericStack+depth-2); loadDouble(1,kNumericStack+depth-1);
                    math(op); --depth; saveDouble(kNumericStack+depth-1); break;
                case 0x14: case 0x15: case 0x16: case 0x17: case 0x18: case 0x19:
                    if (depth<2 || kinds[depth-1]!=Number || kinds[depth-2]!=Number) return false;
                    loadDouble(0,kNumericStack+depth-2); loadDouble(1,kNumericStack+depth-1);
                    compareDouble(0,1); b(0x0F);
                    switch (op) {
                        case 0x14: b(0x92); break; // setb
                        case 0x15: b(0x97); break; // seta
                        case 0x16: b(0x96); break; // setbe
                        case 0x17: b(0x93); break; // setae
                        case 0x18: b(0x94); break;
                        default: b(0x95); break;
                    }
                    b(0xC0); b(0x0F); b(0xB6); b(0xC0);
                    intToDouble(); --depth; kinds[depth-1]=Boolean; saveDouble(kNumericStack+depth-1); break;
                case 0x23:
                    if (depth<1 || depth>=kStack) return false;
                    loadDouble(0,kNumericStack+depth-1); saveDouble(kNumericStack+depth);
                    kinds[depth]=kinds[depth-1]; ++depth; break;
                case 0x2B:
                    if (depth<1) return false;
                    --depth; break;
                case 0x11:
                    if (mode!=0 || condition || arg!=0 || depth!=1 || kinds[0]!=Boolean) return false;
                    loadDouble(0,kNumericStack);
                    b(0x66); b(0x0F); b(0xEF); b(0xC9); // pxor xmm1,xmm1
                    compareDouble(0,1); exitPatch=jcc(0x84);
                    depth=0; condition=true; break;
                case 0x0A:
                    if (mode!=0 || arg!=0 || !condition || depth!=0 || j+2!=ops.size()) return false;
                    b(0x41); b(0xFF); b(0xCB);
                    patch(jcc(0x85),start); movEax(1); b(0xC3);
                    terminal=true; break;
                case 0x0B: case 0x0D:
                    if (mode==0 || arg!=0 || j+2!=ops.size()) return false;
                    if (op==0x0B) {
                        if (mode!=1 || depth!=0) return false;
                    } else {
                        if (depth!=1 || (mode==2 && kinds[0]!=Number) ||
                            (mode==3 && kinds[0]!=Boolean) || mode==1) return false;
                        loadDouble(0,kNumericStack); saveDouble(kResult);
                    }
                    movEax(3); b(0xC3); terminal=true; break;
                default: return false;
            }
        }
        if (!terminal) return false;
        if (mode==0) {
            patch(exitPatch,bytes.size()); movEax(kBudget+2);
            b(0x44); b(0x29); b(0xD8); b(0xC3);
        }
        const size_t bailout=bytes.size();
        b(0x31); b(0xC0); b(0xC3);
        for (size_t pos:overflow) patch(pos,bailout);
        return true;
    }
};

static std::unique_ptr<Block> allocate(const std::vector<uint8_t>& bytes) {
    std::unique_ptr<Block> block(new Block());
    block->size = bytes.size();
#if defined(_WIN32)
    block->memory = VirtualAlloc(nullptr, block->size, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
    if (!block->memory) return nullptr;
    std::memcpy(block->memory, bytes.data(), bytes.size());
    DWORD previous = 0;
    if (!VirtualProtect(block->memory, block->size, PAGE_EXECUTE_READ, &previous)) return nullptr;
    if (!FlushInstructionCache(GetCurrentProcess(), block->memory, block->size)) return nullptr;
#else
    block->memory = mmap(nullptr, block->size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (block->memory == MAP_FAILED) { block->memory = nullptr; return nullptr; }
    std::memcpy(block->memory, bytes.data(), bytes.size());
    if (mprotect(block->memory, block->size, PROT_READ | PROT_EXEC) != 0) return nullptr;
    char *start = static_cast<char *>(block->memory);
    __builtin___clear_cache(start, start + block->size);
#endif
    block->entry = reinterpret_cast<Entry>(block->memory);
    return block;
}

static thread_local std::map<int,std::unique_ptr<Block>> blocks;
static thread_local int nextHandle = 1;

static int compile(const std::vector<int>& ops) {
    try {
        if (blocks.size() >= kMaxBlocks || nextHandle == INT_MAX) return 0;
        Emitter emitter;
        if (!emitter.generate(ops)) return 0;
        auto block = allocate(emitter.bytes);
        if (!block) return 0;
        int handle = nextHandle++;
        blocks.emplace(handle, std::move(block));
        return handle;
    } catch (...) { return 0; }
}

// The only native state visible to Haxe is the transactional array of int32s.
static int run(int handle, int32_t *locals) {
    auto found = blocks.find(handle);
    if (found == blocks.end() || found->second->numericMode != -1 || !locals) return 0;
    int32_t cells[kLocals + kStack] = {};
    std::memcpy(cells, locals, kLocals * sizeof(int32_t));
    int status = found->second->entry(cells);
    if (status > 0 && status <= kBudget + 2) {
        std::memcpy(locals,cells,kLocals * sizeof(int32_t));
        return status;
    }
    return 0;
}
static int compileNumeric(const std::vector<int>& ops,const std::vector<double>& constants,int mode,int regions=0) {
    try {
        if (blocks.size()>=kMaxBlocks || nextHandle==INT_MAX) return 0;
        NumericEmitter emitter(mode,regions);
        if (!emitter.generateNumeric(ops,constants)) return 0;
        auto block=allocate(emitter.bytes);
        if (!block) return 0;
        block->numericMode=mode; block->maxSlot=emitter.maxSlot; block->memoryRegions=regions;
        if (regions>0) block->vector=vectorPlan(ops,constants,regions);
        int handle=nextHandle++;
        blocks.emplace(handle,std::move(block));
        return handle;
    } catch (...) { return 0; }
}
static int runNumeric(int handle,double *locals,int count,int mode,double *result) {
    auto found=blocks.find(handle);
    if (found==blocks.end() || mode<0 || found->second->numericMode!=mode || found->second->memoryRegions!=0 ||
        count<0 || count>kLocals || count<=found->second->maxSlot ||
        !locals || !result) return 0;
    for (int i=0;i<count;++i) if (!finiteNumber(locals[i])) return 0;
    // External native libraries can alter IEEE rounding/trap modes. Do
    // not execute SSE code with non-default rounding, FTZ/DAZ or traps.
    unsigned int mxcsr=_mm_getcsr();
    if ((mxcsr & 0xffc0u)!=0x1f80u) return 0;
    double cells[kNumericStack+kStack]={};
    std::memcpy(cells,locals,count*sizeof(double));
    int status=found->second->entry(cells);
    _mm_setcsr(mxcsr);
    if ((mode==0 && status>0 && status<=kBudget+2) || (mode!=0 && status==3)) {
        if (mode==0) std::memcpy(locals,cells,count*sizeof(double));
        *result=cells[kResult];
        return status;
    }
    return 0;
}
// A memory block is never allowed to run through the plain numeric
// entry. Validate the complete layout and allocate private data + dirty
// cells. Neither the VM heap nor the caller buffers change on failure.
static int runMemory(int handle,double *locals,int count,
                     const std::vector<int>& layout,std::vector<double>& data,
                     std::vector<double>& dirty,int limit=0,int* usedWidth=nullptr) {
    if (usedWidth) *usedWidth=0;
    auto found=blocks.find(handle);
    if (found==blocks.end() || found->second->numericMode!=0 ||
        found->second->memoryRegions<=0 || !locals ||
        count<0 || count>kLocals || count<=found->second->maxSlot ||
        layout.size()!=static_cast<size_t>(found->second->memoryRegions*2))
        return 0;
    int total=0;
    for (size_t i=0;i<layout.size();i+=2) {
        int base=layout[i],length=layout[i+1];
        if (base<0 || length<=0 || length>kMaxMemoryWindow ||
            static_cast<int64_t>(base)+length>INT_MAX) return 0;
        total+=length;
    }
    if (data.size()!=static_cast<size_t>(total)) return 0;
    for (int i=0;i<count;++i) if (!finiteNumber(locals[i])) return 0;
    for (double n:data) if (!finiteNumber(n)) return 0;
    unsigned int mxcsr=_mm_getcsr();
    if ((mxcsr & 0xffc0u)!=0x1f80u) return 0;
    try {
        if (limit>=2 && found->second->vector) {
            int width=limit>=4 && simdWidth()>=4?4:2;
            int vectorStatus=runVector(*found->second->vector,locals,layout,data,dirty,width);
            _mm_setcsr(mxcsr);
            if (vectorStatus>0) {
                if (usedWidth) *usedWidth=width;
                return vectorStatus;
            }
        }
        std::vector<double> cells(kMemoryData+2*total,0.0);
        std::memcpy(cells.data(),locals,count*sizeof(double));
        std::memcpy(cells.data()+kMemoryData,data.data(),total*sizeof(double));
        int offset=0;
        for (size_t i=0;i<layout.size();i+=2) {
            int32_t meta[4]={layout[i],layout[i+1],kMemoryData+offset,kMemoryData+total+offset};
            for (int j=0;j<4;++j)
                std::memcpy(&cells[kMemoryMeta+(i/2)*4+j],&meta[j],sizeof(int32_t));
            offset+=layout[i+1];
        }
        int status=found->second->entry(cells.data());
        _mm_setcsr(mxcsr);
        if (status<=0 || status>kBudget+2) return 0;
        // Allocate the flags before touching the caller-owned buffers.
        dirty.assign(cells.begin()+kMemoryData+total,cells.end());
        std::memcpy(locals,cells.data(),count*sizeof(double));
        std::memcpy(data.data(),cells.data()+kMemoryData,total*sizeof(double));
        return status;
    } catch (...) { _mm_setcsr(mxcsr); return 0; }
}
static void release(int handle) { blocks.erase(handle); }
#else
static int compile(const std::vector<int>&) { return 0; }
static int run(int, int32_t *) { return 0; }
static int compileNumeric(const std::vector<int>&,const std::vector<double>&,int,int=0) { return 0; }
static int runNumeric(int,double *,int,int,double *) { return 0; }
static int runMemory(int,double *,int,const std::vector<int>&,std::vector<double>&,std::vector<double>&,int=0,int* width=nullptr) { if (width) *width=0; return 0; }
static int simdWidth() { return 0; }
static void release(int) {}
#endif
} // namespace epsilon_jit
')
#end
class NativeJit {
    public static inline var BUDGET:Int = 4096;
    public static inline var MEMORY_REGIONS:Int = 8;
    public static inline var MEMORY_WINDOW:Int = 4096;

    #if cpp
    @:functionCode('return epsilon_jit::simdWidth();')
    #end
    public static function simdWidth():Int return 0;

    #if cpp
    @:functionCode('return epsilon_jit::supported();')
    #end
    public static function supported():Bool {
        return false;
    }

    #if cpp
    @:functionCode('
        if (ops->length <= 0 || ops->length > 256) return 0;
        try {
            std::vector<int> program;
            program.reserve(ops->length);
            for (int i = 0; i < ops->length; ++i) program.push_back(ops->__get(i));
            return epsilon_jit::compile(program);
        } catch (...) { return 0; }
    ')
    #end
    public static function compile(ops:Array<Int>):Int {
        return 0;
    }

    #if cpp
    @:functionCode('
        if (values->length != 256) return 0;
        int32_t slots[256];
        for (int i = 0; i < 256; ++i) slots[i] = values->__get(i);
        int status = epsilon_jit::run(handle, slots);
        if (status > 0) {
            for (int i = 0; i < 256; ++i) output->push(slots[i]);
        }
        return status;
    ')
    #end
    private static function runNative(handle:Int, values:Array<Int>, output:Array<Int>):Int {
        return 0;
    }

    public static function runInto(handle:Int, values:Array<Int>, output:Array<Int>):Int {
        if (values==output) return 0;
        output.resize(0);
        var status = runNative(handle,values,output);
        if (status <= 0 || output.length != 256) return 0;
        for (i in 0...256) values[i] = output[i];
        return status;
    }

    // Compatibility API for tests/embedders; the hot engine uses runInto.
    public static function run(handle:Int, values:Array<Int>):Int {
        return runInto(handle,values,[]);
    }

    #if cpp
    @:functionCode('
        if (ops->length <= 0 || ops->length > 256 || constants->length > 128) return 0;
        try {
            std::vector<int> program;
            std::vector<double> numbers;
            for (int i=0;i<ops->length;++i) program.push_back(ops->__get(i));
            for (int i=0;i<constants->length;++i) numbers.push_back(constants->__get(i));
            return epsilon_jit::compileNumeric(program,numbers,mode);
        } catch (...) { return 0; }
    ')
    #end
    public static function compileNumeric(ops:Array<Int>, constants:Array<Float>, mode:Int):Int {
        return 0;
    }

    #if cpp
    @:functionCode('
        if (values->length > 256) return 0;
        double slots[256] = {};
        double result = 0.0;
        for (int i=0;i<values->length;++i) slots[i]=values->__get(i);
        int status=epsilon_jit::runNumeric(handle,slots,values->length,mode,&result);
        if (status>0) {
            output->push(result);
            if (mode==0)
                for (int i=0;i<values->length;++i) output->push(slots[i]);
        }
        return status;
    ')
    #end
    private static function runNumericNative(handle:Int, values:Array<Float>, mode:Int, output:Array<Float>):Int {
        return 0;
    }

    // Caller owns the reusable output buffer. Never alias it with values.
    // Success leaves the return value in output[0].
    public static function runNumericInto(handle:Int, values:Array<Float>, mode:Int, output:Array<Float>):Int {
        if (values==output) return 0;
        output.resize(0);
        var status = runNumericNative(handle,values,mode,output);
        if (status <= 0 || output.length != (mode == 0 ? values.length + 1 : 1))
            return 0;
        if (mode == 0) for (i in 0...values.length) values[i] = output[i+1];
        return status;
    }

    // The engine no longer allocates this result object on every call.
    public static function runNumeric(handle:Int, values:Array<Float>, mode:Int):{status:Int,result:Float} {
        var output:Array<Float> = [];
        var status = runNumericInto(handle,values,mode,output);
        return {status:status,result:status>0 ? output[0] : 0.0};
    }

    #if cpp
    @:functionCode('
        if (ops->length <= 0 || ops->length > 256 || constants->length > 128 ||
            regions<=0 || regions>epsilon_jit::kMaxMemoryRegions) return 0;
        try {
            std::vector<int> program;
            std::vector<double> numbers;
            for (int i=0;i<ops->length;++i) program.push_back(ops->__get(i));
            for (int i=0;i<constants->length;++i) numbers.push_back(constants->__get(i));
            return epsilon_jit::compileNumeric(program,numbers,0,regions);
        } catch (...) { return 0; }
    ')
    #end
    public static function compileMemory(ops:Array<Int>,constants:Array<Float>,regions:Int):Int {
        return 0;
    }

    #if cpp
    @:functionCode('
        if (values->length > 256 || layout->length > epsilon_jit::kMaxMemoryRegions*2 ||
            data->length > epsilon_jit::kMaxMemoryRegions*epsilon_jit::kMaxMemoryWindow) return 0;
        try {
            double slots[256]={};
            for (int i=0;i<values->length;++i) slots[i]=values->__get(i);
            std::vector<int> meta;
            std::vector<double> payload,dirty;
            for (int i=0;i<layout->length;++i) meta.push_back(layout->__get(i));
            payload.reserve(data->length);
            for (int i=0;i<data->length;++i) payload.push_back(data->__get(i));
            int width=0;
            int status=epsilon_jit::runMemory(handle,slots,values->length,meta,payload,dirty,simdLimit,&width);
            if (status>0) {
                for (int i=0;i<values->length;++i) output->push(slots[i]);
                for (double n:payload) output->push(n);
                for (double n:dirty) output->push(n);
                output->push(static_cast<double>(width));
            }
            return status;
        } catch (...) { return 0; }
    ')
    #end
    private static function runMemoryNative(handle:Int,values:Array<Float>,layout:Array<Int>,
        data:Array<Float>,output:Array<Float>,simdLimit:Int):Int { return 0; }

    // Output layout: updated locals, numeric memory payload, dirty flags, SIMD width.
    // Only the private numeric local buffer is changed here. The runtime
    // validates/commits actual fields and array elements separately.
    public static function runMemoryInto(handle:Int,values:Array<Float>,layout:Array<Int>,
        data:Array<Float>,output:Array<Float>,simdLimit:Int=4):Int {
        if (values==output || data==output || values==data) return 0;
        output.resize(0);
        var status=runMemoryNative(handle,values,layout,data,output,simdLimit);
        if (status<=0 || status>BUDGET+2 ||
            output.length!=values.length+2*data.length+1) return 0;
        var width=output[output.length-1];
        if (width!=0.0 && width!=2.0 && width!=4.0) return 0;
        for (i in 0...values.length) values[i]=output[i];
        return status;
    }

    #if cpp
    @:functionCode('epsilon_jit::release(handle);')
    #end
    public static function release(handle:Int):Void {}
}
