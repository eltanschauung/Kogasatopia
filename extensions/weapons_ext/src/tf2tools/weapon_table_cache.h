// Fixed, game-thread-only metadata. Private and temporary tables bypass it.
#pragma once
#include <array>
#include <cstdint>
namespace weapons_tables {
struct Entry {
    const void *table = nullptr;
    bool weapon = false;
    int ownerOffset = -1;
};
class Cache {
    std::array<Entry, 512> rows_{};
    Entry &row(const void *ptr) {
        auto hash = reinterpret_cast<uintptr_t>(ptr);
        return rows_[((hash >> 4) ^ (hash >> 13)) & (rows_.size() - 1)];
    }
public:
    Entry *lookup(const void *ptr) {
        if (!ptr) return nullptr;
        auto &e = row(ptr);
        return e.table == ptr ? &e : nullptr;
    }
    void publish(const void *ptr, bool weapon, bool stable) {
        if (ptr && stable) row(ptr) = {ptr, weapon, -1};
    }
    void reset() { rows_ = {}; }
};
}
