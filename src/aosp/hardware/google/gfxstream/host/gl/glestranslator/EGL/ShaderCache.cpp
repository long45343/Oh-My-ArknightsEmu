// Copyright (C) 2021 The Android Open Source Project
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
// http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

#include "ShaderCache.h"

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <list>
#include <mutex>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

#ifdef _WIN32
#include <windows.h>
#endif

namespace {

constexpr char kMagic[8] = {'G', 'F', 'X', 'S', 'C', 'A', '0', '1'};
constexpr uint32_t kFormatVersion = 1;
constexpr size_t kMaxEntries = 16384;
constexpr size_t kMaxTotalBytes = 128ULL * 1024ULL * 1024ULL;
constexpr size_t kMaxLoadEntries = 32768;
constexpr size_t kMaxKeyLen = 1ULL * 1024ULL * 1024ULL;
constexpr size_t kMaxValLen = 32ULL * 1024ULL * 1024ULL;
constexpr size_t kFlushThreshold = 64;

struct CacheHeader {
    char magic[8];
    uint32_t version;
    uint32_t count;
};

struct CacheEntry {
    std::string key;
    std::vector<uint8_t> value;
};

class PersistentShaderCache {
public:
    static PersistentShaderCache& Instance() {
        static PersistentShaderCache instance;
        return instance;
    }

    void Put(const void* key, EGLsizeiANDROID keySize, const void* value, EGLsizeiANDROID valueSize) {
        if (!key || !value || keySize <= 0 || valueSize < 0) {
            return;
        }
        const size_t ksz = static_cast<size_t>(keySize);
        const size_t vsz = static_cast<size_t>(valueSize);
        if (ksz > kMaxKeyLen || vsz > kMaxValLen) {
            return;
        }

        std::string keyStr(static_cast<const char*>(key), ksz);
        std::vector<uint8_t> valVec(vsz);
        if (vsz > 0) {
            std::memcpy(valVec.data(), value, vsz);
        }

        std::vector<std::pair<std::string, std::vector<uint8_t>>> snapshot;
        std::string savePath;
        bool shouldFlush = false;

        {
            std::lock_guard<std::mutex> lock(mutex_);
            EnsureLoadedLocked();

            auto it = map_.find(keyStr);
            if (it != map_.end()) {
                totalBytes_ -= it->second->key.size() + it->second->value.size();
                it->second->value = std::move(valVec);
                totalBytes_ += it->second->key.size() + it->second->value.size();
                lru_.splice(lru_.begin(), lru_, it->second);
            } else {
                lru_.push_front(CacheEntry{keyStr, std::move(valVec)});
                map_.emplace(lru_.front().key, lru_.begin());
                totalBytes_ += ksz + vsz;
            }
            EvictLocked();

            ++dirtyCount_;
            if (!cachePath_.empty() && dirtyCount_ >= kFlushThreshold) {
                SnapshotLocked(&snapshot);
                savePath = cachePath_;
                dirtyCount_ = 0;
                shouldFlush = true;
            }
        }

        if (shouldFlush) {
            WriteToDisk(savePath, snapshot);
        }
    }

    EGLsizeiANDROID Get(const void* key, EGLsizeiANDROID keySize, void* value, EGLsizeiANDROID valueSize) {
        if (!key || keySize <= 0) {
            return 0;
        }
        std::string keyStr(static_cast<const char*>(key), static_cast<size_t>(keySize));

        std::lock_guard<std::mutex> lock(mutex_);
        EnsureLoadedLocked();

        auto it = map_.find(keyStr);
        if (it == map_.end()) {
            return 0;
        }

        lru_.splice(lru_.begin(), lru_, it->second);
        const auto& val = it->second->value;
        if (value != nullptr && val.size() <= static_cast<size_t>(valueSize)) {
            if (!val.empty()) {
                std::memcpy(value, val.data(), val.size());
            }
        }
        return static_cast<EGLsizeiANDROID>(val.size());
    }

    ~PersistentShaderCache() {
        std::vector<std::pair<std::string, std::vector<uint8_t>>> snapshot;
        std::string savePath;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (!loaded_ || cachePath_.empty() || dirtyCount_ == 0 || lru_.empty()) {
                return;
            }
            SnapshotLocked(&snapshot);
            savePath = cachePath_;
            dirtyCount_ = 0;
        }
        WriteToDisk(savePath, snapshot);
    }

private:
    PersistentShaderCache() = default;

    void EnsureLoadedLocked() {
        if (loaded_) {
            return;
        }
        loaded_ = true;

        const char* envPath = std::getenv("GFXSTREAM_SHADER_CACHE_PATH");
        if (!envPath || envPath[0] == '\0') {
            return;
        }
        cachePath_ = envPath;

        std::ifstream in(cachePath_, std::ios::binary);
        if (!in.is_open()) {
            return;
        }

        CacheHeader hdr{};
        if (!in.read(reinterpret_cast<char*>(&hdr), sizeof(hdr))) {
            return;
        }
        if (std::memcmp(hdr.magic, kMagic, sizeof(kMagic)) != 0 ||
            hdr.version != kFormatVersion ||
            hdr.count > kMaxLoadEntries) {
            return;
        }

        size_t loadedCount = 0;
        for (uint32_t i = 0; i < hdr.count; ++i) {
            uint32_t klen = 0;
            uint32_t vlen = 0;
            if (!in.read(reinterpret_cast<char*>(&klen), sizeof(klen)) ||
                !in.read(reinterpret_cast<char*>(&vlen), sizeof(vlen))) {
                break;
            }
            if (klen == 0 || klen > kMaxKeyLen || vlen > kMaxValLen) {
                break;
            }
            std::string k(klen, '\0');
            if (!in.read(&k[0], klen)) {
                break;
            }
            std::vector<uint8_t> v(vlen);
            if (vlen > 0 && !in.read(reinterpret_cast<char*>(v.data()), vlen)) {
                break;
            }
            if (map_.find(k) == map_.end()) {
                lru_.push_back(CacheEntry{std::move(k), std::move(v)});
                auto lit = std::prev(lru_.end());
                map_.emplace(lit->key, lit);
                totalBytes_ += lit->key.size() + lit->value.size();
                ++loadedCount;
            }
        }
        EvictLocked();

        std::fprintf(stderr, "ShaderCache: loaded %zu blobs (%zu KiB) from %s\n",
                     loadedCount, totalBytes_ / 1024, cachePath_.c_str());
        std::fflush(stderr);
    }

    void EvictLocked() {
        while ((lru_.size() > kMaxEntries || totalBytes_ > kMaxTotalBytes) && !lru_.empty()) {
            const auto& back = lru_.back();
            totalBytes_ -= back.key.size() + back.value.size();
            map_.erase(back.key);
            lru_.pop_back();
        }
    }

    void SnapshotLocked(std::vector<std::pair<std::string, std::vector<uint8_t>>>* out) const {
        out->reserve(lru_.size());
        for (const auto& entry : lru_) {
            out->emplace_back(entry.key, entry.value);
        }
    }

    static void WriteToDisk(
        const std::string& path,
        const std::vector<std::pair<std::string, std::vector<uint8_t>>>& entries) {
        const std::string tmpPath = path + ".tmp";
        {
            std::ofstream out(tmpPath, std::ios::binary | std::ios::trunc);
            if (!out.is_open()) {
                return;
            }
            CacheHeader hdr{};
            std::memcpy(hdr.magic, kMagic, sizeof(kMagic));
            hdr.version = kFormatVersion;
            hdr.count = static_cast<uint32_t>(entries.size());
            out.write(reinterpret_cast<const char*>(&hdr), sizeof(hdr));
            size_t totalBytes = 0;
            for (const auto& [k, v] : entries) {
                const uint32_t klen = static_cast<uint32_t>(k.size());
                const uint32_t vlen = static_cast<uint32_t>(v.size());
                out.write(reinterpret_cast<const char*>(&klen), sizeof(klen));
                out.write(reinterpret_cast<const char*>(&vlen), sizeof(vlen));
                out.write(k.data(), klen);
                if (vlen > 0) {
                    out.write(reinterpret_cast<const char*>(v.data()), vlen);
                }
                totalBytes += klen + vlen;
            }
            out.flush();
            if (!out.good()) {
                return;
            }
            out.close();
#ifdef _WIN32
            if (!MoveFileExA(tmpPath.c_str(), path.c_str(), MOVEFILE_REPLACE_EXISTING)) {
                return;
            }
#else
            if (std::rename(tmpPath.c_str(), path.c_str()) != 0) {
                return;
            }
#endif
            std::fprintf(stderr, "ShaderCache: saved %zu blobs (%zu KiB) to %s\n",
                         entries.size(), totalBytes / 1024, path.c_str());
            std::fflush(stderr);
        }
    }

    std::mutex mutex_;
    bool loaded_ = false;
    std::string cachePath_;
    std::list<CacheEntry> lru_;
    std::unordered_map<std::string, std::list<CacheEntry>::iterator> map_;
    size_t totalBytes_ = 0;
    size_t dirtyCount_ = 0;
};

}  // namespace

void SetBlob(const void* key, EGLsizeiANDROID keySize, const void* value, EGLsizeiANDROID valueSize) {
    PersistentShaderCache::Instance().Put(key, keySize, value, valueSize);
}

EGLsizeiANDROID GetBlob(const void* key, EGLsizeiANDROID keySize, void* value, EGLsizeiANDROID valueSize) {
    return PersistentShaderCache::Instance().Get(key, keySize, value, valueSize);
}
