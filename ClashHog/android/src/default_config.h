#pragma once

namespace crh::android {

// Written to crhelper.cfg on first start. Every game-build value starts unset on purpose.
inline constexpr const char* kDefaultConfig = R"CFG(# crhelper 설정 - 앱 안의 [설정] 에서 수정하고 저장하면 바로 다시 불러옴 (재설치 필요 없음)
# 형식: key = value   (# 뒤는 주석, 값 unset = 미설정)

# ---------- 봇 ----------
bot.dryRun = 1            # 1 = 판단만 로그에 표시하고 터치는 안 함. 좌표 확인 끝나면 0
bot.tickMs = 50
bot.requeue = 1           # 오토팜: 전투가 끝나면 확인 -> 전투 버튼 자동 터치

# ---------- 게임 규칙 (빌드마다 확인) ----------
rules.secondsPerElixir = 2.8
rules.regulationSeconds = 180

# ---------- 화면 좌표 (픽셀, 기기 해상도 기준) ----------
# 손패 카드 4장의 중심
screen.slot0 = unset      # 예: 290,2150
screen.slot1 = unset
screen.slot2 = unset
screen.slot3 = unset
# 아레나: x0,y0 = 내 쪽 왼쪽 아래 모서리(타일 0,0) 픽셀, tileW/tileH = 타일 1칸 픽셀 크기
screen.arena = unset      # 예: 40,1830,56.7,52.0
screen.okButton = unset   # 전투 결과 화면 확인 버튼
screen.battleButton = unset

# ---------- libg.so 오프셋 (이 빌드에서 직접 측정한 값만) ----------
offsets.module = libg.so
offsets.buildId = unset   # 첫 실행 시 로그에 측정값이 나옴(E12)
offsets.imageSize = unset
offsets.battle.chain = unset        # RVA, off1, off2 ... -> battle 객체
offsets.battle.time = unset         # 0x..:i32:<틱/초>
offsets.battle.elixirRate = unset   # 선택
offsets.battle.localPlayer = unset
offsets.player.index = unset
offsets.player.elixir = unset       # 0x..:i32:<스케일>
offsets.player.hand = unset
offsets.player.handStride = unset
offsets.player.handEntryData = unset
offsets.player.nextCard = unset
offsets.data.name = unset
offsets.battle.objectArray = unset
offsets.battle.objectCount = unset
offsets.obj.id = unset
offsets.obj.owner = unset
offsets.obj.x = unset               # 0x..:i32:<타일당 단위>
offsets.obj.y = unset
offsets.obj.hp = unset
offsets.obj.data = unset
names.kingTower = unset             # 데이터 내부 이름, 쉼표 구분
names.princessTower = unset
# alias.<내부 이름> = <카드 영문명>   예: alias.IceGolemite = Ice Golem

# ---------- 호그 2.6 운영 (미보정 시작값, 리플레이 보고 조정) ----------
policy.hogBridgeY = 14.5
policy.cannonPullY = 11.0
policy.cannonPullDx = 0.5
policy.cannonTriggerY = 17.0
policy.musketeerDefY = 4.5
policy.musketeerDefDx = 2.5
policy.iceGolemKiteY = 12.0
policy.iceGolemKiteDx = 1.5
policy.leakElixir = 9.6
policy.punishOppElixir = 3.0
policy.fireballMinValue = 5
policy.logMinValue = 3
policy.openWithCycle = 1
policy.fireballTowerDamage = unset  # 내 카드 레벨 기준 타워 피해 (게임 데이터)
policy.logTowerDamage = unset
)CFG";

}  // namespace crh::android
