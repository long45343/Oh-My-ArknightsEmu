// libdl_android 链接期桩。
//
// 目标 .so 运行时从 guest 的 /system/lib64/libdl_android.so 解析这些符号，
// 但 NDK sysroot 里没有这个库，链接时会缺符号。这里提供同名 SONAME 的空实现，
// 只用于满足链接器：产物 DT_NEEDED 记为 libdl_android.so，运行时由系统提供真身。
#include <dlfcn.h>

extern "C" {

void* android_dlopen_ext(const char* filename, int flag, const void* extinfo) {
  (void)extinfo;
  return dlopen(filename, flag);
}

void* android_create_namespace(const char* name,
                               const char* ld_library_path,
                               const char* default_library_path,
                               uint64_t type,
                               const char* permitted_when_isolated_path,
                               void* parent) {
  (void)name;
  (void)ld_library_path;
  (void)default_library_path;
  (void)type;
  (void)permitted_when_isolated_path;
  (void)parent;
  return nullptr;
}

void* android_get_exported_namespace(const char* name) {
  (void)name;
  return nullptr;
}

bool android_link_namespaces(void* from, void* to, const char* shared_libs) {
  (void)from;
  (void)to;
  (void)shared_libs;
  return false;
}

bool android_init_anonymous_namespace(const char* shared_libs, bool is_isolated) {
  (void)shared_libs;
  (void)is_isolated;
  return false;
}

int android_get_application_target_sdk_version() {
  return 0;
}

}  // extern "C"
