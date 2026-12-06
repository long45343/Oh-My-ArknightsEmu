/*
 * 最小 libziparchive 兼容层（头文件 + 直接可用的极简实现）。
 *
 * 为什么需要：翻译器里只有 native_bridge/arm64/digitalis_app_support.cc 用到它，
 * 用途是「APK 内 .so 的抽取回落路径」（针对 Qt 6 预编译应用）。普通 APK（含明日方舟）
 * 不走这条路。AOSP 的 libziparchive 依赖 libbase/libutils 一大串，为了构建闭包干净，
 * 这里重写一个只覆盖该 TU 实际调用的 4 个函数的最小实现：
 *   OpenArchive / CloseArchive / FindEntry / ExtractEntryToFile
 *
 * 当前策略：OpenArchive 直接返回失败，调用方按既有逻辑回落到其它加载路径。
 * 若将来要支持 Qt 预编译应用，再补真正的 ZIP 解析（存储/deflate）。
 */
#ifndef BERBERIS_SHIM_ZIPARCHIVE_ZIP_ARCHIVE_H_
#define BERBERIS_SHIM_ZIPARCHIVE_ZIP_ARCHIVE_H_

#include <cstdint>
#include <string_view>

typedef void* ZipArchiveHandle;

struct ZipEntry {
  uint32_t index;
  uint32_t offset;
  uint32_t compressed_length;
  uint32_t uncompressed_length;
  uint16_t compression_method;
};

// 与 AOSP 一致：返回 0 表示成功。
int OpenArchive(const char* path, ZipArchiveHandle* handle);
void CloseArchive(ZipArchiveHandle handle);
int FindEntry(ZipArchiveHandle handle, std::string_view entry_name, ZipEntry* out);
int32_t ExtractEntryToFile(ZipArchiveHandle handle, ZipEntry* entry, int fd);

#endif  // BERBERIS_SHIM_ZIPARCHIVE_ZIP_ARCHIVE_H_
