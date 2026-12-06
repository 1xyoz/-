#pragma once
#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include "crh/cards.h"
#include "crh/config_file.h"

namespace crh::android {

// One numeric field of a game object: "offset[:type[:scale]]", e.g. "0x48:i32:1000".
// type: i32 (default), u8, f32. value = raw / scale.
struct FieldSpec {
    enum class Type { I32, U8, F32 };
    int64_t offset = 0;
    Type type = Type::I32;
    double scale = 1.0;
};
std::optional<FieldSpec> ParseFieldSpec(std::string_view text);

// Every value here is build-specific and comes from the config file (offsets.* keys). Nothing is
// built in: the reader stays off until the required ones are set and the build id matches.
// Offsets are relative to libg.so's load base (RVA) for battle.chain[0], otherwise byte offsets
// inside the object named by the key.
struct GameOffsets {
    std::string moduleName = "libg.so";
    std::optional<std::string> buildId;        // NT_GNU_BUILD_ID of the libg.so these offsets came from
    std::optional<uint64_t> imageSize;

    std::optional<std::vector<int64_t>> battleChain;  // [RVA, off1, off2, ...] -> battle object (0 outside battle)
    std::optional<FieldSpec> battleTime;              // battle clock, seconds after scale
    std::optional<FieldSpec> battleElixirRate;        // optional: elixir per second after scale
    std::optional<int64_t> localPlayer;               // battle + off -> local player object pointer
    std::optional<FieldSpec> playerIndex;             // player field compared with object owner
    std::optional<FieldSpec> elixir;                  // player field, elixir after scale (0..10)
    std::optional<int64_t> hand;                      // player + off -> first hand entry pointer
    std::optional<int64_t> handStride;                // bytes between hand entry pointers
    std::optional<int64_t> handEntryData;             // optional: entry + off -> card data pointer
    std::optional<int64_t> nextCard;                  // optional: player + off -> next card entry pointer
    std::optional<int64_t> dataName;                  // card data + off -> const char* internal name
    std::optional<int64_t> objectArray;               // battle + off -> pointer to array of object pointers
    std::optional<FieldSpec> objectCount;             // battle field: number of objects in the array
    std::optional<FieldSpec> objId;
    std::optional<FieldSpec> objOwner;
    std::optional<FieldSpec> objX;                    // scale = game units per tile
    std::optional<FieldSpec> objY;
    std::optional<FieldSpec> objHp;
    std::optional<int64_t> objData;                   // object + off -> card data pointer

    std::vector<std::string> kingTowerNames;          // internal data names of crown towers
    std::vector<std::string> princessTowerNames;
    std::map<std::string, Card> aliases;              // normalized internal name -> card

    static GameOffsets FromConfig(const ConfigFile& cfg, std::vector<std::string>& badKeys);
    std::vector<std::string> MissingRequired() const;
};

}  // namespace crh::android
