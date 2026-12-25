#include <cstdio>
#include <cstring>

int main(int argc, char** argv) {
    if (argc < 2 || std::strcmp(argv[1], "version") == 0 ||
        std::strcmp(argv[1], "--version") == 0) {
        std::puts("{\"version\":\"6.3.2.0\"}");
        return 0;
    }
    std::puts("{\"errcode\":0,\"version\":\"6.3.2.0\"}");
    return 0;
}
