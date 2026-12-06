#pragma once
#include <cstdint>
#include <optional>
#include <span>
#include <string_view>

namespace crh {

enum Trait : uint32_t {
    kTroop = 1u << 0,
    kBuilding = 1u << 1,
    kSpell = 1u << 2,
    kAir = 1u << 3,
    kTargetsBuildings = 1u << 4,
    kHitsAir = 1u << 5,
    kSplash = 1u << 6,
    kSwarm = 1u << 7,
    kTank = 1u << 8,
    kWinCondition = 1u << 9,
    kRanged = 1u << 10,
    kChampion = 1u << 11,
    kMirror = 1u << 12,
    kMelee = 1u << 13,
    kHighDps = 1u << 14,
    kSpawner = 1u << 15,  // keeps producing or drops units that share a card name with playable cards
};

// X(Id, "Display name", elixir cost, traits)
// Costs are the published card costs; the bridge may override them with the value read from game data.
// Traits are qualitative roles for the policy, not game stats.
#define CRH_CARD_TABLE(X)                                                                          \
    X(Unknown, "Unknown", 0, 0)                                                                    \
    /* our deck: Hog 2.6 */                                                                        \
    X(Musketeer, "Musketeer", 4, kTroop | kHitsAir | kRanged)                                      \
    X(HogRider, "Hog Rider", 4, kTroop | kTargetsBuildings | kWinCondition | kMelee)               \
    X(Fireball, "Fireball", 4, kSpell | kSplash | kHitsAir)                                        \
    X(Log, "The Log", 2, kSpell | kSplash)                                                         \
    X(Cannon, "Cannon", 3, kBuilding)                                                              \
    X(IceGolem, "Ice Golem", 2, kTroop | kTargetsBuildings | kTank | kMelee)                       \
    X(IceSpirit, "Ice Spirit", 1, kTroop | kHitsAir | kSplash)                                     \
    X(Skeletons, "Skeletons", 1, kTroop | kSwarm | kMelee)                                         \
    /* troops */                                                                                   \
    X(Knight, "Knight", 3, kTroop | kMelee | kTank)                                                \
    X(Archers, "Archers", 3, kTroop | kHitsAir | kRanged)                                          \
    X(Goblins, "Goblins", 2, kTroop | kSwarm | kMelee)                                             \
    X(Giant, "Giant", 5, kTroop | kTargetsBuildings | kTank | kWinCondition | kMelee)              \
    X(Pekka, "P.E.K.K.A", 7, kTroop | kTank | kMelee | kHighDps)                                   \
    X(Minions, "Minions", 3, kTroop | kAir | kHitsAir | kSwarm | kRanged)                          \
    X(Balloon, "Balloon", 5, kTroop | kAir | kTargetsBuildings | kWinCondition)                    \
    X(Witch, "Witch", 5, kTroop | kHitsAir | kRanged | kSplash | kSpawner)                         \
    X(Barbarians, "Barbarians", 5, kTroop | kSwarm | kMelee)                                       \
    X(Golem, "Golem", 8, kTroop | kTargetsBuildings | kTank | kWinCondition | kMelee | kSpawner)   \
    X(Valkyrie, "Valkyrie", 4, kTroop | kMelee | kSplash)                                          \
    X(SkeletonArmy, "Skeleton Army", 3, kTroop | kSwarm | kMelee)                                  \
    X(Bomber, "Bomber", 2, kTroop | kRanged | kSplash)                                             \
    X(BabyDragon, "Baby Dragon", 4, kTroop | kAir | kHitsAir | kSplash | kRanged)                  \
    X(Prince, "Prince", 5, kTroop | kMelee | kHighDps)                                             \
    X(Wizard, "Wizard", 5, kTroop | kHitsAir | kRanged | kSplash)                                  \
    X(MiniPekka, "Mini P.E.K.K.A", 4, kTroop | kMelee | kHighDps)                                  \
    X(SpearGoblins, "Spear Goblins", 2, kTroop | kHitsAir | kRanged | kSwarm)                      \
    X(GiantSkeleton, "Giant Skeleton", 6, kTroop | kTank | kMelee)                                 \
    X(MinionHorde, "Minion Horde", 5, kTroop | kAir | kHitsAir | kSwarm | kRanged)                 \
    X(IceWizard, "Ice Wizard", 3, kTroop | kHitsAir | kRanged | kSplash)                           \
    X(RoyalGiant, "Royal Giant", 6, kTroop | kTargetsBuildings | kTank | kWinCondition | kRanged)  \
    X(ThreeMusketeers, "Three Musketeers", 9, kTroop | kHitsAir | kRanged)                         \
    X(DarkPrince, "Dark Prince", 4, kTroop | kMelee | kSplash)                                     \
    X(Princess, "Princess", 3, kTroop | kHitsAir | kRanged | kSplash)                              \
    X(InfernoDragon, "Inferno Dragon", 4, kTroop | kAir | kHitsAir | kHighDps)                     \
    X(ElectroWizard, "Electro Wizard", 4, kTroop | kHitsAir | kRanged)                             \
    X(Miner, "Miner", 3, kTroop | kWinCondition | kMelee)                                          \
    X(Sparky, "Sparky", 6, kTroop | kRanged | kSplash | kTank)                                     \
    X(Lumberjack, "Lumberjack", 4, kTroop | kMelee | kHighDps)                                     \
    X(MegaMinion, "Mega Minion", 3, kTroop | kAir | kHitsAir)                                      \
    X(Guards, "Guards", 3, kTroop | kSwarm | kMelee)                                               \
    X(Bowler, "Bowler", 5, kTroop | kRanged | kSplash | kTank)                                     \
    X(Executioner, "Executioner", 5, kTroop | kHitsAir | kRanged | kSplash)                        \
    X(Bandit, "Bandit", 3, kTroop | kMelee)                                                        \
    X(NightWitch, "Night Witch", 4, kTroop | kMelee | kSpawner)                                    \
    X(Bats, "Bats", 2, kTroop | kAir | kHitsAir | kSwarm)                                          \
    X(RoyalGhost, "Royal Ghost", 3, kTroop | kMelee | kSplash)                                     \
    X(RamRider, "Ram Rider", 5, kTroop | kTargetsBuildings | kWinCondition | kMelee)               \
    X(BattleRam, "Battle Ram", 4, kTroop | kTargetsBuildings | kWinCondition | kMelee | kSpawner)  \
    X(GoblinGang, "Goblin Gang", 3, kTroop | kSwarm | kMelee | kHitsAir)                           \
    X(Hunter, "Hunter", 4, kTroop | kHitsAir | kRanged | kHighDps)                                 \
    X(Zappies, "Zappies", 4, kTroop | kHitsAir | kRanged)                                          \
    X(EliteBarbarians, "Elite Barbarians", 6, kTroop | kMelee | kHighDps)                          \
    X(MegaKnight, "Mega Knight", 7, kTroop | kTank | kMelee | kSplash)                             \
    X(FlyingMachine, "Flying Machine", 4, kTroop | kAir | kHitsAir | kRanged)                      \
    X(MagicArcher, "Magic Archer", 4, kTroop | kHitsAir | kRanged)                                 \
    X(RoyalHogs, "Royal Hogs", 5, kTroop | kTargetsBuildings | kWinCondition | kSwarm | kMelee)    \
    X(RoyalRecruits, "Royal Recruits", 7, kTroop | kSwarm | kMelee)                                \
    X(Rascals, "Rascals", 5, kTroop | kHitsAir | kRanged | kSwarm)                                 \
    X(CannonCart, "Cannon Cart", 5, kTroop | kRanged)                                              \
    X(WallBreakers, "Wall Breakers", 2, kTroop | kTargetsBuildings | kWinCondition | kSwarm)       \
    X(ElectroDragon, "Electro Dragon", 5, kTroop | kAir | kHitsAir | kRanged | kSplash)            \
    X(Firecracker, "Firecracker", 3, kTroop | kHitsAir | kRanged | kSplash)                        \
    X(GoblinGiant, "Goblin Giant", 6, kTroop | kTargetsBuildings | kTank | kWinCondition)          \
    X(ElixirGolem, "Elixir Golem", 3, kTroop | kTargetsBuildings | kTank | kWinCondition)          \
    X(BattleHealer, "Battle Healer", 4, kTroop | kMelee)                                           \
    X(SkeletonDragons, "Skeleton Dragons", 4, kTroop | kAir | kHitsAir | kSplash)                  \
    X(MotherWitch, "Mother Witch", 4, kTroop | kHitsAir | kRanged)                                 \
    X(ElectroSpirit, "Electro Spirit", 1, kTroop | kHitsAir)                                       \
    X(ElectroGiant, "Electro Giant", 7, kTroop | kTargetsBuildings | kTank | kWinCondition)        \
    X(FireSpirit, "Fire Spirit", 1, kTroop | kHitsAir | kSplash)                                   \
    X(HealSpirit, "Heal Spirit", 1, kTroop)                                                        \
    X(SkeletonBarrel, "Skeleton Barrel", 3, kTroop | kAir | kTargetsBuildings | kWinCondition)     \
    X(DartGoblin, "Dart Goblin", 3, kTroop | kHitsAir | kRanged)                                   \
    X(Fisherman, "Fisherman", 3, kTroop | kMelee)                                                  \
    X(Phoenix, "Phoenix", 4, kTroop | kAir | kHitsAir)                                             \
    /* champions */                                                                                \
    X(GoldenKnight, "Golden Knight", 4, kTroop | kChampion | kMelee)                               \
    X(ArcherQueen, "Archer Queen", 5, kTroop | kChampion | kHitsAir | kRanged)                     \
    X(SkeletonKing, "Skeleton King", 4, kTroop | kChampion | kMelee | kSplash)                     \
    X(MightyMiner, "Mighty Miner", 4, kTroop | kChampion | kMelee | kHighDps)                      \
    X(Monk, "Monk", 5, kTroop | kChampion | kMelee)                                                \
    X(LittlePrince, "Little Prince", 3, kTroop | kChampion | kHitsAir | kRanged)                   \
    /* spells */                                                                                   \
    X(Arrows, "Arrows", 3, kSpell | kSplash | kHitsAir)                                            \
    X(Zap, "Zap", 2, kSpell | kSplash | kHitsAir)                                                  \
    X(Rocket, "Rocket", 6, kSpell | kSplash | kHitsAir)                                            \
    X(Lightning, "Lightning", 6, kSpell | kHitsAir)                                                \
    X(Poison, "Poison", 4, kSpell | kSplash | kHitsAir)                                            \
    X(Freeze, "Freeze", 4, kSpell | kSplash | kHitsAir)                                            \
    X(Rage, "Rage", 2, kSpell)                                                                     \
    X(Tornado, "Tornado", 3, kSpell | kSplash | kHitsAir)                                          \
    X(Clone, "Clone", 3, kSpell)                                                                   \
    X(Earthquake, "Earthquake", 3, kSpell | kSplash)                                               \
    X(BarbarianBarrel, "Barbarian Barrel", 2, kSpell | kSplash)                                    \
    X(GiantSnowball, "Giant Snowball", 2, kSpell | kSplash | kHitsAir)                             \
    X(RoyalDelivery, "Royal Delivery", 3, kSpell | kSplash)                                        \
    X(GoblinBarrel, "Goblin Barrel", 3, kSpell | kWinCondition | kSpawner)                         \
    X(Graveyard, "Graveyard", 5, kSpell | kWinCondition | kSpawner)                                \
    X(Mirror, "Mirror", 0, kSpell | kMirror)                                                       \
    /* buildings */                                                                                \
    X(Tesla, "Tesla", 4, kBuilding | kHitsAir)                                                     \
    X(InfernoTower, "Inferno Tower", 5, kBuilding | kHitsAir | kHighDps)                           \
    X(BombTower, "Bomb Tower", 4, kBuilding | kSplash)                                             \
    X(XBow, "X-Bow", 6, kBuilding | kWinCondition)                                                 \
    X(Mortar, "Mortar", 4, kBuilding | kWinCondition | kSplash)                                    \
    X(GoblinHut, "Goblin Hut", 5, kBuilding | kSpawner)                                            \
    X(Furnace, "Furnace", 4, kBuilding | kSpawner)                                                 \
    X(Tombstone, "Tombstone", 3, kBuilding | kSpawner)                                             \
    X(ElixirCollector, "Elixir Collector", 6, kBuilding)                                           \
    X(GoblinCage, "Goblin Cage", 4, kBuilding | kSpawner)                                          \
    X(GoblinDrill, "Goblin Drill", 4, kBuilding | kWinCondition | kSpawner)

enum class Card : uint16_t {
#define CRH_X(id, name, cost, traits) id,
    CRH_CARD_TABLE(CRH_X)
#undef CRH_X
    Count
};

struct CardInfo {
    Card id;
    std::string_view name;
    int elixir;
    uint32_t traits;
};

const CardInfo& Info(Card c);
std::span<const CardInfo> AllCards();
inline bool Has(Card c, uint32_t traitMask) { return (Info(c).traits & traitMask) != 0; }
inline int Cost(Card c) { return Info(c).elixir; }
inline std::string_view Name(Card c) { return Info(c).name; }

// Case-, space- and punctuation-insensitive lookup ("hog rider", "HogRider", "Mini P.E.K.K.A").
// Internal game names that differ from the display name are mapped through the config file aliases.
std::optional<Card> CardFromName(std::string_view name);
std::string NormalizeCardName(std::string_view name);

}  // namespace crh
