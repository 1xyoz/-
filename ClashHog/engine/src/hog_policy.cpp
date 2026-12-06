#include "crh/hog_policy.h"

#include <algorithm>
#include <set>

#include "crh/korean.h"

namespace crh {
namespace {

bool IsGroundBuildingTargeter(Card c) { return Has(c, kTroop) && Has(c, kTargetsBuildings) && !Has(c, kAir); }

int LeadPriority(Card c) {
    if (Has(c, kTargetsBuildings) && Has(c, kWinCondition)) return 5;
    if (Has(c, kHighDps)) return 4;
    if (Has(c, kTank)) return 3;
    if (Has(c, kRanged)) return 2;
    return 1;
}

// Value of a group: each distinct card counted once (a Skeleton Army is 3 elixir, not 15 skeletons).
template <typename Range>
int DistinctValue(const Range& units) {
    std::set<Card> cards;
    for (const UnitView* u : units) {
        if (u->card != Card::Unknown) cards.insert(u->card);
    }
    int v = 0;
    for (Card c : cards) v += Cost(c);
    return v;
}

bool Loggable(const UnitView& u) {
    if (u.isAir || u.isSpellEffect || Has(u.card, kAir | kBuilding | kTank)) return false;
    return Has(u.card, kSwarm) || (Has(u.card, kTroop) && Cost(u.card) <= 3);
}

}  // namespace

bool HogPolicy::IsHogCounter(Card c) {
    if (Has(c, kBuilding)) return true;
    if (Has(c, kTroop) && Has(c, kSwarm) && !Has(c, kAir)) return true;
    if (Has(c, kHighDps)) return true;
    return c == Card::Tornado || c == Card::Fisherman || c == Card::Valkyrie || c == Card::Knight;
}

void HogPolicy::Reset() {
    lastActionTime_ = -1e9;
    responded_.clear();
    tracks_.clear();
}

void HogPolicy::OnExecuted(const Action&, double time) { lastActionTime_ = time; }

void HogPolicy::TrackVelocities(const BattleSnapshot& snap) {
    std::unordered_map<uint32_t, Track> next;
    for (const UnitView& u : snap.units) {
        Track t{u.pos, snap.time, {}};
        if (auto it = tracks_.find(u.id); it != tracks_.end()) {
            const double dt = snap.time - it->second.time;
            t.vel = it->second.vel;
            if (dt > 0.02 && dt < 1.0) {
                const Vec2 v = (u.pos - it->second.pos) * static_cast<float>(1.0 / dt);
                // Reject teleports (respawned id, bad read): nothing in the game moves 10 tiles/s.
                if (v.IsFinite() && v.Length() < 10.0f) t.vel = v;
            } else if (dt <= 0.02) {
                t = it->second;
            }
        }
        next.emplace(u.id, t);
    }
    tracks_.swap(next);
}

Vec2 HogPolicy::Predict(const UnitView& u, float seconds) const {
    auto it = tracks_.find(u.id);
    if (it == tracks_.end()) return u.pos;
    return u.pos + it->second.vel * seconds;
}

Vec2 HogPolicy::Clamp(Vec2 p, bool ourSideOnly) const {
    const ArenaLayout& a = cfg_.arena;
    p.x = std::clamp(p.x, 0.5f, a.width - 0.5f);
    p.y = std::clamp(p.y, 0.5f, ourSideOnly ? a.riverMinY - 0.5f : a.height - 0.5f);
    return p;
}

void HogPolicy::MarkResponded(const Threat& t, double now) {
    for (const UnitView* u : t.units) responded_[u->id] = now;
}

std::vector<HogPolicy::Threat> HogPolicy::FindThreats(const BattleSnapshot& snap, double now) const {
    std::vector<Threat> threats;
    for (Lane lane : {Lane::Left, Lane::Right}) {
        Threat t{lane, {}, nullptr, cfg_.arena.height, 0};
        for (const UnitView& u : snap.units) {
            if (u.owner != Side::Enemy || u.isSpellEffect || !cfg_.arena.InBounds(u.pos)) continue;
            if (Has(u.card, kBuilding) && u.card != Card::GoblinDrill) continue;
            if (u.pos.y >= cfg_.threatLineY || cfg_.arena.LaneOf(u.pos) != lane) continue;
            if (auto it = responded_.find(u.id); it != responded_.end() && now - it->second < cfg_.respondCooldown) continue;
            t.units.push_back(&u);
            t.depth = std::min(t.depth, u.pos.y);
            if (!t.lead || LeadPriority(u.card) > LeadPriority(t.lead->card) ||
                (LeadPriority(u.card) == LeadPriority(t.lead->card) && u.pos.y < t.lead->pos.y)) {
                t.lead = &u;
            }
        }
        if (!t.units.empty()) {
            t.value = DistinctValue(t.units);
            threats.push_back(std::move(t));
        }
    }
    std::sort(threats.begin(), threats.end(), [](const Threat& a, const Threat& b) { return a.depth < b.depth; });
    return threats;
}

std::optional<std::vector<Action>> HogPolicy::Defend(const Threat& t, const BattleSnapshot& snap, float elixir,
                                                     float& reserve) {
    const ArenaLayout& a = cfg_.arena;
    const UnitView& lead = *t.lead;
    const Card L = lead.card;
    const float side = t.lane == Lane::Left ? -1.0f : 1.0f;  // direction from centre toward the lane
    const float laneX = a.LaneX(t.lane);
    const Vec2 cannonSpot{a.CenterX() + side * cfg_.cannonPullDx, cfg_.cannonPullY};
    const Vec2 muskSpot{laneX - side * cfg_.musketeerDefDx, cfg_.musketeerDefY};
    const Vec2 kiteSpot{a.CenterX() - side * cfg_.iceGolemKiteDx, cfg_.iceGolemKiteY};
    const Vec2 onLead = Predict(lead, 0.5f);
    const bool deep = t.depth <= cfg_.lateDefenceY;

    std::vector<Action> plan;
    float budget = elixir;
    auto take = [&](Card c, Vec2 p, const char* why) {
        if (!snap.hand.Holds(c) || budget < static_cast<float>(Cost(c))) return false;
        if (std::any_of(plan.begin(), plan.end(), [&](const Action& x) { return x.card == c; })) return false;
        budget -= static_cast<float>(Cost(c));
        plan.push_back(Action{c, Clamp(p, !Has(c, kSpell)), 0.0, std::string(why) + " (" + std::string(KoreanName(L)) + ")"});
        return true;
    };
    auto wait = [&](Card c) {
        if (snap.hand.Holds(c)) reserve += static_cast<float>(Cost(c));
        return std::nullopt;
    };

    if (IsGroundBuildingTargeter(L)) {
        if (lead.pos.y > cfg_.cannonTriggerY) return wait(Card::Cannon);
        if (!deep && take(Card::Cannon, cannonSpot, "대포로 끌기")) {
            if (Has(L, kTank) || t.value >= 7) take(Card::Musketeer, muskSpot, "대포 뒤 머스킷");
            else if (t.value >= 5) take(Card::IceSpirit, onLead, "지원 유닛에 얼음 정령");
            return plan;
        }
        if (Has(L, kTank) || t.value >= 6) {
            if (take(Card::Musketeer, muskSpot, "머스킷 화력")) {
                take(Card::Skeletons, onLead, "해골로 어그로");
                return plan;
            }
        }
        // Without a building: surround it near the tower and freeze it.
        if (lead.pos.y > a.princessTowerY + 5.0f) return wait(Card::Skeletons);
        if (take(Card::Skeletons, {lead.pos.x, lead.pos.y - 1.0f}, "해골로 포위")) {
            take(Card::IceSpirit, onLead, "얼음 정령 빙결");
            return plan;
        }
        if (take(Card::Musketeer, muskSpot, "머스킷 화력") || take(Card::IceSpirit, onLead, "얼음 정령 빙결")) return plan;
        return std::nullopt;
    }

    if (lead.isAir || Has(L, kAir)) {
        if (Has(L, kTargetsBuildings)) {  // Balloon, Skeleton Barrel
            if (take(Card::Musketeer, muskSpot, "공중 윈컨에 머스킷")) {
                if (lead.pos.y <= cfg_.cannonTriggerY) take(Card::Cannon, cannonSpot, "대포로 끌기");
                else take(Card::IceSpirit, onLead, "얼음 정령 빙결");
                return plan;
            }
            if (lead.pos.y > cfg_.cannonTriggerY) return wait(Card::Cannon);
            if (take(Card::Cannon, cannonSpot, "대포로 공중 끌기")) {
                take(Card::IceSpirit, onLead, "얼음 정령 빙결");
                return plan;
            }
            if (take(Card::IceSpirit, onLead, "얼음 정령 빙결")) return plan;
            return std::nullopt;
        }
        if (Has(L, kSwarm) && t.value <= 3 && take(Card::IceSpirit, onLead, "작은 공중 유닛에 얼음 정령")) return plan;
        if (take(Card::Musketeer, muskSpot, "공중 유닛에 머스킷")) {
            if (L == Card::InfernoDragon) take(Card::IceSpirit, onLead, "인페르노 리셋");
            return plan;
        }
        if (deep && take(Card::IceSpirit, onLead, "얼음 정령으로 시간 끌기")) return plan;
        return std::nullopt;
    }

    if (Has(L, kMelee) && (Has(L, kTank) || Has(L, kHighDps))) {
        if (!deep && take(Card::IceGolem, kiteSpot, "얼음 골렘 반대 라인 유도")) {
            take(Card::Musketeer, muskSpot, "유도 뒤 머스킷");
            return plan;
        }
        if (!Has(L, kSplash) && take(Card::Skeletons, onLead, "해골로 어그로")) {
            take(Card::Cannon, cannonSpot, "대포로 어그로");
            return plan;
        }
        if (take(Card::Cannon, cannonSpot, "대포로 어그로")) {
            take(Card::Musketeer, muskSpot, "머스킷 화력");
            return plan;
        }
        if (deep && take(Card::IceSpirit, onLead, "얼음 정령으로 시간 끌기")) return plan;
        return std::nullopt;
    }

    if (Has(L, kRanged)) {
        if (L == Card::Sparky && take(Card::IceSpirit, onLead, "스파키 충전 리셋")) return plan;
        if (take(Card::IceGolem, {lead.pos.x, lead.pos.y - 1.5f}, "얼음 골렘 탱킹")) return plan;
        if (take(Card::Skeletons, onLead, "원거리 유닛에 해골")) return plan;
        if (deep && take(Card::Musketeer, muskSpot, "머스킷 교환")) return plan;
        return std::nullopt;
    }

    // Other ground troops (Knight, Valkyrie, swarms the Log rule did not take, ...).
    if (Cost(L) >= 4 && !deep && take(Card::Cannon, cannonSpot, "대포로 어그로")) return plan;
    if (take(Card::IceGolem, deep ? Vec2{lead.pos.x, lead.pos.y - 1.5f} : kiteSpot, "얼음 골렘 탱킹/유도")) return plan;
    if (deep && (take(Card::Skeletons, onLead, "해골로 시간 끌기") || take(Card::IceSpirit, onLead, "얼음 정령으로 시간 끌기"))) {
        return plan;
    }
    return std::nullopt;
}

std::optional<std::vector<Action>> HogPolicy::SpellValue(const BattleSnapshot& snap, const OpponentModel& opp,
                                                         float elixir) const {
    const ArenaLayout& a = cfg_.arena;

    if (snap.hand.Holds(Card::Fireball) && elixir >= static_cast<float>(Cost(Card::Fireball))) {
        int bestValue = 0;
        Vec2 bestPos{};
        for (const UnitView& c : snap.units) {
            if (c.owner != Side::Enemy || c.isSpellEffect || Has(c.card, kTank | kBuilding)) continue;
            const Vec2 center = Predict(c, cfg_.fireballLeadSec);
            std::vector<const UnitView*> hit;
            for (const UnitView& u : snap.units) {
                if (u.owner == Side::Enemy && !u.isSpellEffect && !Has(u.card, kTank | kBuilding) &&
                    Distance(Predict(u, cfg_.fireballLeadSec), center) <= cfg_.fireballRadius) {
                    hit.push_back(&u);
                }
            }
            int value = DistinctValue(hit);
            for (Lane lane : {Lane::Left, Lane::Right}) {
                const TowerView* tw = snap.Tower(Side::Enemy, lane == Lane::Left ? TowerSlot::Left : TowerSlot::Right);
                if (tw && tw->alive && Distance(a.EnemyPrincessTower(lane), center) <= cfg_.fireballRadius + 1.0f) {
                    value += cfg_.towerValue;
                }
            }
            if (value > bestValue) {
                bestValue = value;
                bestPos = center;
            }
        }
        if (bestValue >= cfg_.fireballMinValue) {
            return std::vector<Action>{
                Action{Card::Fireball, Clamp(bestPos, false), 0.0, "파이어볼 가치 " + std::to_string(bestValue)}};
        }
    }

    if (snap.hand.Holds(Card::Log) && elixir >= static_cast<float>(Cost(Card::Log))) {
        // Keep the Log for Goblin Barrel when it may be in their hand, unless the swarm is on our side.
        const bool barrelThreat =
            opp.deck.IsKnown(Card::GoblinBarrel) && opp.deck.PlaysUntilAvailable(Card::GoblinBarrel).value_or(0) == 0;
        int bestValue = 0;
        Vec2 bestPos{};
        for (const UnitView& anchor : snap.units) {
            if (anchor.owner != Side::Enemy || !Loggable(anchor)) continue;
            if (barrelThreat && anchor.pos.y >= a.riverMinY) continue;
            const Vec2 start = Predict(anchor, 0.3f) - Vec2{0.0f, 1.0f};
            std::vector<const UnitView*> hit;
            for (const UnitView& u : snap.units) {
                if (u.owner != Side::Enemy || !Loggable(u)) continue;
                const Vec2 p = Predict(u, 0.3f);
                if (std::abs(p.x - start.x) <= cfg_.logHalfWidth && p.y >= start.y && p.y <= start.y + cfg_.logLength) {
                    hit.push_back(&u);
                }
            }
            const int value = DistinctValue(hit);
            if (value > bestValue) {
                bestValue = value;
                bestPos = start;
            }
        }
        if (bestValue >= cfg_.logMinValue) {
            return std::vector<Action>{Action{Card::Log, Clamp(bestPos, false), 0.0, "통나무 가치 " + std::to_string(bestValue)}};
        }
    }
    return std::nullopt;
}

std::optional<std::vector<Action>> HogPolicy::SpellFinish(const BattleSnapshot& snap, float elixir) const {
    if (!cfg_.fireballTowerDamage && !cfg_.logTowerDamage) return std::nullopt;
    const ArenaLayout& a = cfg_.arena;
    const bool fb = snap.hand.Holds(Card::Fireball);
    const bool lg = snap.hand.Holds(Card::Log);
    for (TowerSlot slot : {TowerSlot::Left, TowerSlot::Right, TowerSlot::King}) {
        const TowerView* tw = snap.Tower(Side::Enemy, slot);
        if (!tw || !tw->alive || tw->hp <= 0) continue;
        const Vec2 pos = slot == TowerSlot::King ? Vec2{a.CenterX(), a.height - a.kingTowerY}
                                                 : a.EnemyPrincessTower(slot == TowerSlot::Left ? Lane::Left : Lane::Right);
        if (fb && cfg_.fireballTowerDamage && tw->hp <= *cfg_.fireballTowerDamage && elixir >= 4.0f) {
            return std::vector<Action>{Action{Card::Fireball, pos, 0.0, "파이어볼로 타워 마무리"}};
        }
        if (lg && cfg_.logTowerDamage && tw->hp <= *cfg_.logTowerDamage && elixir >= 2.0f) {
            return std::vector<Action>{Action{Card::Log, pos - Vec2{0.0f, 1.5f}, 0.0, "통나무로 타워 마무리"}};
        }
        if (fb && lg && cfg_.fireballTowerDamage && cfg_.logTowerDamage &&
            tw->hp <= *cfg_.fireballTowerDamage + *cfg_.logTowerDamage && elixir >= 6.0f) {
            return std::vector<Action>{Action{Card::Fireball, pos, 0.0, "파볼+통나무로 타워 마무리"},
                                       Action{Card::Log, pos - Vec2{0.0f, 1.5f}, 0.0, "파볼+통나무로 타워 마무리"}};
        }
    }
    return std::nullopt;
}

Lane HogPolicy::PickAttackLane(const BattleSnapshot& snap, const OpponentModel& opp) const {
    const TowerView* l = snap.Tower(Side::Enemy, TowerSlot::Left);
    const TowerView* r = snap.Tower(Side::Enemy, TowerSlot::Right);
    if (l && r) {
        if (l->alive != r->alive) return l->alive ? Lane::Left : Lane::Right;
        if (l->hp != r->hp) return l->hp < r->hp ? Lane::Left : Lane::Right;
    }
    if (!opp.history.empty()) return Opposite(cfg_.arena.LaneOf(opp.history.back().pos));
    return Lane::Left;
}

std::optional<std::vector<Action>> HogPolicy::Offense(const BattleSnapshot& snap, const OpponentModel& opp,
                                                      float elixir) const {
    if (!snap.hand.Holds(Card::HogRider) || elixir < static_cast<float>(Cost(Card::HogRider))) return std::nullopt;
    const ArenaLayout& a = cfg_.arena;
    const double now = snap.time;
    std::optional<Lane> lane;
    std::string why;

    for (const UnitView& u : snap.units) {
        if (u.owner == Side::Enemy && Has(u.card, kBuilding) && Has(u.card, kWinCondition) && u.card != Card::GoblinDrill) {
            lane = a.LaneOf(u.pos);
            why = "공성 건물 호그로 철거";
            break;
        }
    }
    if (!lane) {
        for (Lane l : {Lane::Left, Lane::Right}) {
            std::vector<const UnitView*> ours;
            bool contested = false;
            for (const UnitView& u : snap.units) {
                if (a.LaneOf(u.pos) != l || u.isSpellEffect) continue;
                if (u.owner == Side::Mine && Has(u.card, kTroop) && u.pos.y >= 10.0f) ours.push_back(&u);
                if (u.owner == Side::Enemy && !u.isAir && u.pos.y < a.riverMinY) contested = true;
            }
            if (!contested && DistinctValue(ours) >= cfg_.counterpushMinValue) {
                lane = l;
                why = "역공";
                break;
            }
        }
    }
    if (!lane && !opp.history.empty()) {
        const PlayEvent& last = opp.history.back();
        if (now - last.time <= cfg_.heavyCommitWindow && opp.CostOf(last) >= cfg_.heavyCommitCost &&
            last.pos.y >= cfg_.heavyCommitBackY) {
            lane = Opposite(a.LaneOf(last.pos));
            why = "상대 " + std::string(KoreanName(last.card)) + " 뒤에 투자 - 반대 라인 압박";
        }
    }
    if (!lane && !opp.history.empty() && opp.elixir.Value() <= cfg_.punishOppElixir) {
        lane = PickAttackLane(snap, opp);
        why = "상대 엘릭서 부족 - 압박";
    }
    if (!lane && opp.deck.FullyKnown() && !opp.deck.MayHaveInHand(IsHogCounter)) {
        lane = PickAttackLane(snap, opp);
        why = "상대 호그 카운터가 손에 없음";
    }
    if (!lane && elixir >= cfg_.leakElixir && (!opp.history.empty() || !cfg_.openWithCycle)) {
        lane = PickAttackLane(snap, opp);
        why = "엘릭서 낭비 방지";
    }
    if (!lane) return std::nullopt;

    const Vec2 bridge{a.LaneX(*lane), cfg_.hogBridgeY};
    std::vector<Action> plan{Action{Card::HogRider, bridge, 0.0, why}};
    const bool counterLikely = opp.deck.MayHaveInHand(IsHogCounter);
    if (counterLikely && snap.hand.Holds(Card::IceSpirit) && elixir >= 5.0f) {
        plan.push_back(Action{Card::IceSpirit, bridge, 0.0, "호그 지원 얼음 정령"});
    }
    return plan;
}

std::optional<std::vector<Action>> HogPolicy::Cycle(const BattleSnapshot& snap, float elixir, bool opening) const {
    if (elixir < (opening ? cfg_.openingElixir : cfg_.leakElixir)) return std::nullopt;
    for (Card c : {Card::Skeletons, Card::IceSpirit, Card::IceGolem}) {
        if (snap.hand.Holds(c) && elixir >= static_cast<float>(Cost(c))) {
            const Lane lane = c == Card::IceGolem ? Lane::Left : Lane::Right;
            return std::vector<Action>{
                Action{c, Clamp({cfg_.arena.LaneX(lane), cfg_.cycleBackY}, true), 0.0, "뒤에서 사이클"}};
        }
    }
    return std::nullopt;
}

std::vector<Action> HogPolicy::Decide(const BattleSnapshot& snap, const OpponentModel& opp) {
    if (!snap.inBattle) return {};
    TrackVelocities(snap);
    const double now = snap.time;
    if (now - lastActionTime_ < cfg_.minActionInterval) return {};
    std::erase_if(responded_, [&](const auto& kv) { return now - kv.second > cfg_.respondCooldown * 4; });

    const float elixir = snap.myElixir;
    std::optional<std::vector<Action>> plan;
    float reserve = 0.0f;

    for (const Threat& t : FindThreats(snap, now)) {
        plan = Defend(t, snap, elixir, reserve);
        if (plan) {
            MarkResponded(t, now);
            break;
        }
    }
    if (!plan) plan = SpellValue(snap, opp, elixir);
    if (!plan) plan = SpellFinish(snap, elixir - reserve);
    if (!plan) plan = Offense(snap, opp, elixir - reserve);
    if (!plan && opp.history.empty()) {
        // Opening: nothing seen yet. Either cycle a cheap card at ~full elixir or let Offense open.
        if (cfg_.openWithCycle) plan = Cycle(snap, elixir, true);
    } else if (!plan && reserve <= 0.0f) {
        plan = Cycle(snap, elixir, false);
    }
    if (!plan) return {};

    for (size_t i = 0; i < plan->size(); ++i) (*plan)[i].notBefore = now + cfg_.followUpDelay * static_cast<double>(i);
    return *plan;
}

void ApplyPolicyConfig(const ConfigFile& f, PolicyConfig& c) {
    auto num = [&](const char* key, auto& field) {
        if (auto v = f.GetDouble(std::string("policy.") + key)) field = static_cast<std::remove_reference_t<decltype(field)>>(*v);
    };
#define CRH_P(name) num(#name, c.name)
    CRH_P(minActionInterval); CRH_P(respondCooldown); CRH_P(followUpDelay); CRH_P(threatLineY);
    CRH_P(cannonTriggerY); CRH_P(lateDefenceY); CRH_P(leakElixir); CRH_P(openingElixir); CRH_P(openWithCycle);
    CRH_P(punishOppElixir); CRH_P(heavyCommitCost); CRH_P(heavyCommitBackY); CRH_P(heavyCommitWindow);
    CRH_P(counterpushMinValue); CRH_P(fireballRadius); CRH_P(fireballMinValue); CRH_P(towerValue);
    CRH_P(fireballLeadSec); CRH_P(logHalfWidth); CRH_P(logLength); CRH_P(logMinValue); CRH_P(hogBridgeY);
    CRH_P(cannonPullY); CRH_P(cannonPullDx); CRH_P(musketeerDefY); CRH_P(musketeerDefDx); CRH_P(iceGolemKiteY);
    CRH_P(iceGolemKiteDx); CRH_P(blockAheadY); CRH_P(cycleBackY);
#undef CRH_P
#define CRH_A(name) num("arena." #name, c.arena.name)
    CRH_A(width); CRH_A(height); CRH_A(riverMinY); CRH_A(riverMaxY); CRH_A(leftLaneX); CRH_A(rightLaneX);
    CRH_A(princessTowerY); CRH_A(kingTowerY);
#undef CRH_A
    if (auto v = f.GetI64("policy.fireballTowerDamage")) c.fireballTowerDamage = static_cast<int>(*v);
    if (auto v = f.GetI64("policy.logTowerDamage")) c.logTowerDamage = static_cast<int>(*v);
}

}  // namespace crh
