#pragma once
#include <cmath>

namespace crh {

// Engine arena frame, always from our point of view:
//   x: 0 (our left edge) .. ArenaLayout::width, in tiles
//   y: 0 (our back line) .. ArenaLayout::height, in tiles; increasing y points toward the enemy king.
// The game bridge converts the game's own coordinates (and flips them when we spawn on the other side).
struct Vec2 {
    float x = 0.0f;
    float y = 0.0f;

    constexpr Vec2 operator+(Vec2 o) const { return {x + o.x, y + o.y}; }
    constexpr Vec2 operator-(Vec2 o) const { return {x - o.x, y - o.y}; }
    constexpr Vec2 operator*(float s) const { return {x * s, y * s}; }
    float Length() const { return std::sqrt(x * x + y * y); }
    bool IsFinite() const { return std::isfinite(x) && std::isfinite(y); }
};

inline float Distance(Vec2 a, Vec2 b) { return (a - b).Length(); }

enum class Lane { Left, Right };
enum class Side { Mine, Enemy };

// Arena layout in engine tiles. These are layout assumptions (18x32 tile arena, river in the middle,
// bridges over the princess-tower lanes), not values measured from a game build. Every one of them
// can be overridden from the config file; confirm them against the screen calibration.
struct ArenaLayout {
    float width = 18.0f;
    float height = 32.0f;
    float riverMinY = 15.0f;     // first row of the river (our side ends here)
    float riverMaxY = 17.0f;     // first enemy row
    float leftLaneX = 3.5f;      // princess tower / bridge column, left lane
    float rightLaneX = 14.5f;    // princess tower / bridge column, right lane
    float princessTowerY = 6.5f;
    float kingTowerY = 3.0f;

    float CenterX() const { return width * 0.5f; }
    float LaneX(Lane lane) const { return lane == Lane::Left ? leftLaneX : rightLaneX; }
    Lane LaneOf(Vec2 p) const { return p.x < CenterX() ? Lane::Left : Lane::Right; }
    bool OnOurSide(Vec2 p) const { return p.y < riverMinY; }
    bool InBounds(Vec2 p) const { return p.IsFinite() && p.x >= 0 && p.x <= width && p.y >= 0 && p.y <= height; }
    Vec2 OurPrincessTower(Lane lane) const { return {LaneX(lane), princessTowerY}; }
    Vec2 EnemyPrincessTower(Lane lane) const { return {LaneX(lane), height - princessTowerY}; }
};

inline Lane Opposite(Lane lane) { return lane == Lane::Left ? Lane::Right : Lane::Left; }

}  // namespace crh
