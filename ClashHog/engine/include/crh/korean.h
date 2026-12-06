#pragma once
#include <string>
#include <string_view>

#include "crh/cards.h"
#include "crh/elixir_phase.h"
#include "crh/geometry.h"

namespace crh {

// Korean labels for the in-game log. Names fall back to the English card name.
std::string_view KoreanName(Card c);
std::string_view KoreanLane(Lane lane);
std::string_view KoreanPhase(ElixirPhase p);

}  // namespace crh
