#include <windows.h>
#include <cstdio>
#include <unordered_map>

struct Color {
    unsigned char r;
    unsigned char g;
    unsigned char b;
    unsigned char a;
};

struct Texture2D {
    unsigned int id;
    int width;
    int height;
    int mipmaps;
    int format;
};

using InitWindowFn = void (__cdecl *)(int, int, const char*);
using CloseWindowFn = void (__cdecl *)();
using WindowShouldCloseFn = bool (__cdecl *)();
using SetTargetFPSFn = void (__cdecl *)(int);
using BeginDrawingFn = void (__cdecl *)();
using EndDrawingFn = void (__cdecl *)();
using ClearBackgroundFn = void (__cdecl *)(Color);
using DrawTextFn = void (__cdecl *)(const char*, int, int, int, Color);
using LoadTextureFn = Texture2D (__cdecl *)(const char*);
using UnloadTextureFn = void (__cdecl *)(Texture2D);
using DrawTextureFn = void (__cdecl *)(Texture2D, int, int, Color);

static HMODULE raylibModule = nullptr;
static InitWindowFn initWindow = nullptr;
static CloseWindowFn closeWindow = nullptr;
static WindowShouldCloseFn windowShouldClose = nullptr;
static SetTargetFPSFn setTargetFPS = nullptr;
static BeginDrawingFn beginDrawing = nullptr;
static EndDrawingFn endDrawing = nullptr;
static ClearBackgroundFn clearBackground = nullptr;
static DrawTextFn drawText = nullptr;
static LoadTextureFn loadTexture = nullptr;
static UnloadTextureFn unloadTexture = nullptr;
static DrawTextureFn drawTexture = nullptr;
static std::unordered_map<int, Texture2D> textures;
static int nextTextureHandle = 1;

template<typename T>
static bool loadSymbol(T& target, const char* name) {
    target = reinterpret_cast<T>(GetProcAddress(raylibModule, name));
    return target != nullptr;
}

extern "C" __declspec(dllexport) int game_init(
    const char* raylibPath,
    int width,
    int height,
    const char* title
) {
    if (raylibModule != nullptr) return 1;

    raylibModule = LoadLibraryA(raylibPath);
    if (raylibModule == nullptr) return 0;

    const bool symbolsLoaded =
        loadSymbol(initWindow, "InitWindow") &&
        loadSymbol(closeWindow, "CloseWindow") &&
        loadSymbol(windowShouldClose, "WindowShouldClose") &&
        loadSymbol(setTargetFPS, "SetTargetFPS") &&
        loadSymbol(beginDrawing, "BeginDrawing") &&
        loadSymbol(endDrawing, "EndDrawing") &&
        loadSymbol(clearBackground, "ClearBackground") &&
        loadSymbol(drawText, "DrawText") &&
        loadSymbol(loadTexture, "LoadTexture") &&
        loadSymbol(unloadTexture, "UnloadTexture") &&
        loadSymbol(drawTexture, "DrawTexture");

    if (!symbolsLoaded) {
        FreeLibrary(raylibModule);
        raylibModule = nullptr;
        return 0;
    }

    initWindow(width, height, title);
    setTargetFPS(60);
    return 1;
}

extern "C" __declspec(dllexport) int game_should_close() {
    return raylibModule == nullptr || windowShouldClose() ? 1 : 0;
}

extern "C" __declspec(dllexport) int game_begin_drawing() {
    if (raylibModule == nullptr) return 0;
    beginDrawing();
    return 1;
}

extern "C" __declspec(dllexport) int game_end_drawing() {
    if (raylibModule == nullptr) return 0;
    endDrawing();
    return 1;
}

extern "C" __declspec(dllexport) int game_clear_background(int r, int g, int b, int a) {
    if (raylibModule == nullptr) return 0;
    clearBackground({static_cast<unsigned char>(r), static_cast<unsigned char>(g), static_cast<unsigned char>(b), static_cast<unsigned char>(a)});
    return 1;
}

extern "C" __declspec(dllexport) int game_draw_text(
    const char* text,
    int x,
    int y,
    int fontSize,
    int r,
    int g,
    int b,
    int a
) {
    if (raylibModule == nullptr) return 0;
    drawText(text, x, y, fontSize, {static_cast<unsigned char>(r), static_cast<unsigned char>(g), static_cast<unsigned char>(b), static_cast<unsigned char>(a)});
    return 1;
}

extern "C" __declspec(dllexport) int game_load_sprite(const char* path) {
    if (raylibModule == nullptr) return 0;
    Texture2D texture = loadTexture(path);
    if (texture.id == 0) return 0;

    const int handle = nextTextureHandle++;
    textures.emplace(handle, texture);
    return handle;
}

extern "C" __declspec(dllexport) int game_draw_sprite(int handle, int x, int y) {
    if (raylibModule == nullptr || !textures.count(handle)) return 0;
    drawTexture(textures.at(handle), x, y, {255, 255, 255, 255});
    return 1;
}

extern "C" __declspec(dllexport) int game_unload_sprite(int handle) {
    const auto texture = textures.find(handle);
    if (raylibModule == nullptr || texture == textures.end()) return 0;
    unloadTexture(texture->second);
    textures.erase(texture);
    return 1;
}

extern "C" __declspec(dllexport) int game_close() {
    if (raylibModule == nullptr) return 1;

    for (const auto& texture : textures) {
        unloadTexture(texture.second);
    }
    textures.clear();
    closeWindow();
    FreeLibrary(raylibModule);
    raylibModule = nullptr;
    initWindow = nullptr;
    closeWindow = nullptr;
    windowShouldClose = nullptr;
    setTargetFPS = nullptr;
    beginDrawing = nullptr;
    endDrawing = nullptr;
    clearBackground = nullptr;
    drawText = nullptr;
    loadTexture = nullptr;
    unloadTexture = nullptr;
    drawTexture = nullptr;
    nextTextureHandle = 1;
    return 1;
}