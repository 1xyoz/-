#include "crh/korean.h"

namespace crh {

std::string_view KoreanName(Card c) {
    switch (c) {
        case Card::HogRider: return "호그 라이더";
        case Card::Musketeer: return "머스킷병";
        case Card::Fireball: return "파이어볼";
        case Card::Log: return "통나무";
        case Card::Cannon: return "대포";
        case Card::IceGolem: return "얼음 골렘";
        case Card::IceSpirit: return "얼음 정령";
        case Card::Skeletons: return "해골";
        case Card::Knight: return "기사";
        case Card::Archers: return "궁수";
        case Card::Goblins: return "고블린";
        case Card::Giant: return "자이언트";
        case Card::Pekka: return "페카";
        case Card::Minions: return "미니언";
        case Card::Balloon: return "벌룬";
        case Card::Witch: return "마녀";
        case Card::Barbarians: return "바바리안";
        case Card::Golem: return "골렘";
        case Card::Valkyrie: return "발키리";
        case Card::SkeletonArmy: return "해골 부대";
        case Card::BabyDragon: return "아기 드래곤";
        case Card::Prince: return "왕자";
        case Card::Wizard: return "마법사";
        case Card::MiniPekka: return "미니 페카";
        case Card::MinionHorde: return "미니언 무리";
        case Card::RoyalGiant: return "로얄 자이언트";
        case Card::DarkPrince: return "암흑 왕자";
        case Card::Princess: return "공주";
        case Card::InfernoDragon: return "인페르노 드래곤";
        case Card::ElectroWizard: return "일렉트로 마법사";
        case Card::Miner: return "광부";
        case Card::Sparky: return "스파키";
        case Card::Lumberjack: return "나무꾼";
        case Card::MegaMinion: return "메가 미니언";
        case Card::Executioner: return "망나니";
        case Card::Bandit: return "도적";
        case Card::NightWitch: return "밤의 마녀";
        case Card::Bats: return "박쥐";
        case Card::RamRider: return "램 라이더";
        case Card::BattleRam: return "배틀 램";
        case Card::GoblinGang: return "고블린 갱";
        case Card::Hunter: return "사냥꾼";
        case Card::EliteBarbarians: return "엘리트 바바리안";
        case Card::MegaKnight: return "메가 나이트";
        case Card::RoyalHogs: return "로얄 호그";
        case Card::WallBreakers: return "벽 파괴자";
        case Card::ElectroDragon: return "일렉트로 드래곤";
        case Card::GoblinGiant: return "고블린 자이언트";
        case Card::ElixirGolem: return "엘릭서 골렘";
        case Card::ElectroGiant: return "일렉트로 자이언트";
        case Card::Fisherman: return "어부";
        case Card::Phoenix: return "피닉스";
        case Card::Arrows: return "화살";
        case Card::Zap: return "감전";
        case Card::Rocket: return "로켓";
        case Card::Lightning: return "번개";
        case Card::Poison: return "독";
        case Card::Freeze: return "얼음";
        case Card::Rage: return "분노";
        case Card::Tornado: return "토네이도";
        case Card::Earthquake: return "지진";
        case Card::GoblinBarrel: return "고블린 통";
        case Card::Graveyard: return "무덤";
        case Card::Mirror: return "거울";
        case Card::Tesla: return "테슬라";
        case Card::InfernoTower: return "인페르노 타워";
        case Card::BombTower: return "폭탄 타워";
        case Card::XBow: return "X-보우";
        case Card::Mortar: return "박격포";
        case Card::GoblinHut: return "고블린 오두막";
        case Card::Furnace: return "화로";
        case Card::Tombstone: return "묘비";
        case Card::ElixirCollector: return "엘릭서 펌프";
        default: return Name(c);
    }
}

std::string_view KoreanLane(Lane lane) { return lane == Lane::Left ? "왼쪽" : "오른쪽"; }

std::string_view KoreanPhase(ElixirPhase p) {
    switch (p) {
        case ElixirPhase::Single: return "1배 엘릭서";
        case ElixirPhase::Double: return "2배 엘릭서";
        case ElixirPhase::Triple: return "3배 엘릭서";
    }
    return "?";
}

}  // namespace crh
