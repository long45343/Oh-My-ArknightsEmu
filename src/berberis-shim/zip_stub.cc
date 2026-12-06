// libziparchive 最小实现的桩：见 ziparchive/zip_archive.h 的说明。
#include "ziparchive/zip_archive.h"

int OpenArchive(const char* path, ZipArchiveHandle* handle) {
  (void)path;
  if (handle) {
    *handle = nullptr;
  }
  return -1;
}

void CloseArchive(ZipArchiveHandle handle) {
  (void)handle;
}

int FindEntry(ZipArchiveHandle handle, std::string_view entry_name, ZipEntry* out) {
  (void)handle;
  (void)entry_name;
  (void)out;
  return -1;
}

int32_t ExtractEntryToFile(ZipArchiveHandle handle, ZipEntry* entry, int fd) {
  (void)handle;
  (void)entry;
  (void)fd;
  return -1;
}
