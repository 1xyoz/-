#pragma once
#include <cstdint>
#include <set>
#include <string>
#include <unordered_map>

#include "crh/battle_state.h"
#include "crh/geometry.h"
#include "game_offsets.h"
#include "process_memory.h"

namespace crh::android {

class BattleReader {
public:
    struct Result {
        bool ok = false;
        std::string errorCode;   // "E21" etc. when !ok
        std::string detail;
        BattleSnapshot snap;
        bool hasMemoryRate = false;
        double memoryRate = 0.0;
    };

    BattleReader(ModuleInfo module, GameOffsets offsets, ArenaLayout arena)
        : module_(std::move(module)), off_(std::move(offsets)), arena_(arena) {}

    Result Read();
    // Internal names that did not map to a card since the last call (for E40 hints).
    std::set<std::string> TakeUnknownNames();

private:
    std::optional<uintptr_t> ResolveBattle(std::string& err);
    std::optional<double> Field(uintptr_t obj, const std::optional<FieldSpec>& f) const;
    std::optional<std::string> DataName(uintptr_t data);
    Card CardOfData(uintptr_t data);

    ModuleInfo module_;
    GameOffsets off_;
    ArenaLayout arena_;
    std::unordered_map<uintptr_t, std::string> nameCache_;
    std::set<std::string> unknownNames_;
};

}  // namespace crh::android
