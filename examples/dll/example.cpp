extern "C" __declspec(dllexport) int calculate(int left, int right) {
    return left + right;
}

extern "C" __declspec(dllexport) int textLength(const char* text) {
    int length = 0;
    while (text[length] != '\0') {
        ++length;
    }
    return length;
}

extern "C" __declspec(dllexport) int nextValue() {
    static int value = 0;
    return ++value;
}