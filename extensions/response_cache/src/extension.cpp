// SPDX-License-Identifier: GPL-3.0-or-later
#include "smsdk_ext.h"
#include <safetyhook.hpp>
#include <cstdio>
#include <cstring>
#include <functional>
#include <string_view>

using namespace SourceMod;
namespace {
SafetyHookInline build, findIndex;

// Only the supplied set is immutable during BuildCustomResponseSystemGivenCriteria.
// Do not retain engine strings, assume case folding, or cache the rule scores.
struct BuildScope {
    struct Entry {
        char name[64];
        int index;
    };
    const void *criteria;
    static constexpr size_t size = 512;
    Entry entries[size]{};
    BuildScope *previous;
    static thread_local BuildScope *current;

    explicit BuildScope(const void *set) : criteria(set), previous(current) { current = this; }
    ~BuildScope() { current = previous; }
};
thread_local BuildScope *BuildScope::current = nullptr;

#ifdef VERIFY_CACHE
thread_local unsigned builds, hits, misses, mismatches;
#endif

void *Build(void *self, const char *file, const char *name, void *set, float score) {
    BuildScope scope(set);
#ifdef VERIFY_CACHE
    ++builds;
#endif
    return build.call<void *>(self, file, name, set, score);
}

int FindIndex(const void *set, const char *name) {
    auto *scope = BuildScope::current;
    if (!scope || set != scope->criteria || !name || !*name)
        return findIndex.call<int>(set, name);

    std::string_view key(name);
    if (key.size() >= sizeof(BuildScope::Entry::name))
        return findIndex.call<int>(set, name);
    const auto hash = std::hash<std::string_view>{}(key);
    // Bound collision cost even for unusual server-supplied response scripts.
    for (size_t i = 0; i < 4; ++i) {
        auto &entry = scope->entries[(hash + i) % BuildScope::size];
        if (!entry.name[0]) {
#ifdef VERIFY_CACHE
            ++misses;
#endif
            const int index = findIndex.call<int>(set, name);
            std::memcpy(entry.name, name, key.size() + 1);
            entry.index = index;
            return index;
        }
        if (std::strcmp(entry.name, name) != 0) continue;
#ifdef VERIFY_CACHE
        ++hits;
        const int original = findIndex.call<int>(set, name);
        if (entry.index != original) ++mismatches;
        return original;
#else
        return entry.index;
#endif
    }
#ifdef VERIFY_CACHE
    ++misses;
#endif
    return findIndex.call<int>(set, name);
}

class ResponseCache final : public SDKExtension {
public:
    bool SDK_OnLoad(char *error, size_t length, bool late) override {
        IGameConfig *config = nullptr;
        if (!gameconfs->LoadGameConfigFile("response_cache.games", &config, error, length))
            return false;
        void *builder = nullptr, *finder = nullptr;
        const bool resolved = config->GetMemSig("BuildResponses", &builder) && builder
            && config->GetMemSig("FindIndex", &finder) && finder;
        gameconfs->CloseGameConfigFile(config);
        if (resolved) {
            build = safetyhook::create_inline(builder, Build);
            if (build) findIndex = safetyhook::create_inline(finder, FindIndex);
            if (build && findIndex) return true;
            SDK_OnUnload();
        }
        std::snprintf(error, length, "Cannot resolve or hook TF2 response functions; using stock behavior");
        return false;
    }
    void SDK_OnUnload() override {
        findIndex.reset();
        build.reset();
    }
#ifdef VERIFY_CACHE
    void OnCoreMapStart(edict_t *, int, int) override {
        smutils->LogMessage(myself, "Response cache verification: builds=%u hits=%u misses=%u mismatches=%u",
                            builds, hits, misses, mismatches);
        builds = hits = misses = mismatches = 0;
    }
#endif
};
ResponseCache extension;
}
SMEXT_LINK(&extension)
