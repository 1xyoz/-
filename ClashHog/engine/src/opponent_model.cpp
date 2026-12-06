#include "crh/opponent_model.h"

#include <algorithm>

namespace crh {

void ElixirTracker::Advance(double time, double elixirPerSecond) {
    if (lastTime_ && time > *lastTime_ && elixirPerSecond > 0.0) {
        value_ = std::min(max_, value_ + static_cast<float>((time - *lastTime_) * elixirPerSecond));
    }
    if (!lastTime_ || time > *lastTime_) lastTime_ = time;
}

void ElixirTracker::Spend(int cost) { value_ = std::max(0.0f, value_ - static_cast<float>(cost)); }

DeckTracker::DeckTracker() : queue_(4, Card::Unknown) {}

bool DeckTracker::IsKnown(Card c) const { return std::find(known_.begin(), known_.end(), c) != known_.end(); }

void DeckTracker::OnPlay(Card c) {
    if (c == Card::Unknown) return;
    if (!IsKnown(c) && known_.size() < 8) known_.push_back(c);

    // A card already in the queue cannot be played: the model is out of sync (missed play, or a deck
    // with an effect we don't model). Forget the queue positions but keep the known cards.
    if (std::find(queue_.begin(), queue_.end(), c) != queue_.end()) {
        std::fill(queue_.begin(), queue_.end(), Card::Unknown);
    }
    if (!queue_.empty()) queue_.pop_front();
    if (Has(c, kChampion)) {
        championsOut_.push_back(c);
    } else {
        queue_.push_back(c);
    }
    lastPlayed_ = c;
}

void DeckTracker::OnChampionGone(Card c) {
    auto it = std::find(championsOut_.begin(), championsOut_.end(), c);
    if (it == championsOut_.end()) return;
    championsOut_.erase(it);
    queue_.push_back(c);
}

std::optional<int> DeckTracker::PlaysUntilAvailable(Card c) const {
    if (!IsKnown(c)) return std::nullopt;
    if (std::find(championsOut_.begin(), championsOut_.end(), c) != championsOut_.end()) return std::nullopt;
    for (size_t i = 0; i < queue_.size(); ++i) {
        if (queue_[i] == c) return static_cast<int>(i) + 1;
    }
    // Known, not in the queue, not on the field: in hand — unless the queue still has unknown slots,
    // in which case it could be one of them.
    const bool queueComplete = std::none_of(queue_.begin(), queue_.end(), [](Card q) { return q == Card::Unknown; });
    if (queueComplete) return 0;
    return std::nullopt;
}

std::vector<Card> DeckTracker::KnownHand() const {
    std::vector<Card> hand;
    for (Card c : known_) {
        if (PlaysUntilAvailable(c) == 0) hand.push_back(c);
    }
    return hand;
}

int DeckTracker::UnknownHandSlots() const {
    const bool queueComplete = std::none_of(queue_.begin(), queue_.end(), [](Card q) { return q == Card::Unknown; });
    if (!queueComplete) return 4 - static_cast<int>(KnownHand().size());
    // Queue fully observed: the hand is every deck card not in the queue and not on the field.
    // Known hand cards are certain; the rest of the 4 slots are unseen cards.
    return std::max(0, 4 - static_cast<int>(KnownHand().size()));
}

bool DeckTracker::KnownToHaveInHand(const std::function<bool(Card)>& pred) const {
    for (Card c : KnownHand()) {
        if (pred(c)) return true;
    }
    return false;
}

bool DeckTracker::MayHaveInHand(const std::function<bool(Card)>& pred) const {
    if (KnownToHaveInHand(pred)) return true;
    // Known cards whose queue position is uncertain could still be in hand.
    for (Card c : known_) {
        if (pred(c) && !PlaysUntilAvailable(c).has_value() &&
            std::find(championsOut_.begin(), championsOut_.end(), c) == championsOut_.end()) {
            return true;
        }
    }
    return !FullyKnown() && UnknownHandSlots() > 0;
}

int OpponentModel::CostOf(const PlayEvent& e) const {
    if (e.elixirCost) return *e.elixirCost;
    if (Has(e.card, kMirror)) {
        const Card mirrored = deck.LastPlayed();
        return mirrored == Card::Unknown ? 0 : Cost(mirrored) + 1;
    }
    return Cost(e.card);
}

void OpponentModel::Observe(const BattleSnapshot& snap) {
    elixir.Advance(snap.time, snap.elixirPerSecond);
    for (const PlayEvent& e : snap.enemyPlays) {
        elixir.Spend(CostOf(e));
        deck.OnPlay(e.card);
        history.push_back(e);
    }
}

}  // namespace crh
