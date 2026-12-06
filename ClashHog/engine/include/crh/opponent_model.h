#pragma once
#include <array>
#include <deque>
#include <functional>
#include <optional>
#include <vector>

#include "crh/battle_state.h"
#include "crh/cards.h"

namespace crh {

// Opponent elixir estimate. Exact as long as every play is observed and the opponent has no extra
// elixir sources (Elixir Collector, Elixir Golem blobs are not modelled: the estimate then runs low).
class ElixirTracker {
public:
    ElixirTracker() = default;
    ElixirTracker(float startElixir, float maxElixir) : value_(startElixir), max_(maxElixir) {}

    void Advance(double time, double elixirPerSecond);
    void Spend(int cost);
    float Value() const { return value_; }

private:
    float value_ = 5.0f;  // battles start at 5 elixir (game rule)
    float max_ = 10.0f;
    std::optional<double> lastTime_;
};

// Card cycle model. A deck is 8 cards: 4 in hand, 4 in a queue. A played card goes to the back of the
// queue and the front of the queue enters the hand. A champion leaves the cycle while it is on the
// field and goes to the back of the queue when it dies.
class DeckTracker {
public:
    DeckTracker();

    void OnPlay(Card c);
    void OnChampionGone(Card c);

    const std::vector<Card>& KnownCards() const { return known_; }
    bool FullyKnown() const { return known_.size() >= 8; }
    bool IsKnown(Card c) const;

    // 0 = in hand now, n = playable after n more opponent plays, nullopt = not known to be in the deck
    // or position unknown (seen before the queue model became consistent).
    std::optional<int> PlaysUntilAvailable(Card c) const;
    bool KnownInHand(Card c) const { return PlaysUntilAvailable(c) == 0; }

    // Hand cards the model is certain about, and how many hand slots are still unknown cards.
    std::vector<Card> KnownHand() const;
    int UnknownHandSlots() const;

    // True if some card matching pred may be in hand right now: a known hand card matches, or there are
    // unknown hand slots and the deck is not fully known.
    bool MayHaveInHand(const std::function<bool(Card)>& pred) const;
    bool KnownToHaveInHand(const std::function<bool(Card)>& pred) const;

    Card LastPlayed() const { return lastPlayed_; }
    const std::deque<Card>& Queue() const { return queue_; }

private:
    std::vector<Card> known_;
    std::deque<Card> queue_;  // front enters the hand next; Card::Unknown = slot not observed yet
    std::vector<Card> championsOut_;
    Card lastPlayed_ = Card::Unknown;
};

// Everything the policy knows about the opponent.
struct OpponentModel {
    ElixirTracker elixir;
    DeckTracker deck;
    std::vector<PlayEvent> history;

    void Observe(const BattleSnapshot& snap);
    // Cost actually paid for a play (Mirror costs the mirrored card + 1).
    int CostOf(const PlayEvent& e) const;
};

}  // namespace crh
