# PC Block Launcher Helper

A client script for the Roblox experience **"PC 블록을 던지세요!"** (YEIN STUDIOS),
built on the [1xyoz-ui](https://github.com/1xyoz/1xyoz-ui) menu library.

Measured and verified against **PlaceId `77641286901334`, placeVersion `180`** with a
Delta executor. Every remote and offset used was read from the live game (decompiled
client controllers and `GameConfig`) — nothing is guessed.

## Run

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/1xyoz/-/ccr-e932c829-r4dfct/PCBlockLauncher.lua"))()
```

The raw link works only while the repository is **public**. Press **RightShift** (or the
on-screen `ToggleUI` button) to show/hide the menu.

## Features

| Tab | Feature |
|---|---|
| Launch | **Auto launch** — success-driven: mounts the cannon (teleports to the StandSpot first, since Mount is proximity-validated), fires at full power, waits for the launch to register, repeats. Power / min gap / retry sliders. Premium-block selector (owned only). |
| Launch | **Auto exercise** — sits on your `OcSeat` and auto-types (`PlayPC`) to farm overclock XP, and auto-claims muscle bubbles (`ClaimBubble`). Mutually exclusive with auto launch/mount (they need different spots). |
| Economy | Auto sell duplicates, auto AFK claim, auto equip-best; manual sell / equip buttons. |
| Economy | Auto free rewards (daily / afk / group / like), auto-claim ready achievements, group check, redeem codes. |
| Shop | Buy blocks (x1 / x10) and crates from the live `GameConfig` catalog. Upgrades shown read-only (the game has no client-side purchase remote for them). |
| Movement | Walk speed, jump power, fly (camera-relative, Space/Ctrl), infinite jump, teleport to cannon / to the last landed block (direct `CFrame`, no remote). |
| Info | Live stats (credits, income, multiplier, distances, launches, opened, catalog, overclock XP, zone) and a flight-distance ESP (needs a `Drawing` capable executor). |
| Settings | Anti-AFK, unload. |

## Verified remote signatures (placeVersion 180)

```
Fire(pitch, 0, power, premiumIdOrNil)   pitch = GameConfig.Cannon.pitch (-24), power in [0,1]
Mount()            -- server-validated against cannon proximity
PlayPC()           -- only counts while seated on your OcSeat; raises overclock XP
Sell(id, count)    SellDuplicates()    Equip(id)    Unequip(id)    EquipBest()
BuyBlock(id, count)    BuyCrate(id, n)
ClaimDaily()  ClaimAfk()  ClaimGroupReward()  ClaimLikeReward()  CheckGroup()
ClaimAchievement(id)    ClaimBubble(id)    RedeemCode(code)
```

## Not implemented (left out rather than guessed)

- `UnlockZone`, `LoadBlock`, `Pen*`, teleport/return remotes — their client send-sites were
  not found; `UnlockZone(zoneId)` and `UnlockZone()` were both tested live and did nothing.
  Movement here uses direct `CFrame` instead, so no gameplay feature depends on them.
- Upgrades have no purchase remote in `ReplicatedStorage.Remotes`, so they are read-only.

## Notes

- The real launch cadence is the server cooldown (`baseCooldown` 3 s + flight, up to ~7 s at
  full power), reduced by the `efficiency` upgrade and **not** exposed in client state. Auto
  launch detects each confirmed launch instead of assuming a fixed rate, so it stays optimal.
- Uses only standard Roblox APIs plus `Drawing` (optional, for ESP). State is read from the
  game's own `StateController`.

## License

MIT — see [LICENSE](LICENSE).
