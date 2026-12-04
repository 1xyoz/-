# Baseball Helper (Roblox, Xeno)

`BaseballHelper.lua` is a client script for a Roblox baseball game. Run it with Xeno.

## Features
| 기능 | 설명 |
|---|---|
| Ball ESP | 날아오는 공이 스트라이크존 평면(홈플레이트 기준)을 통과할 위치를 예측해서 반투명 원으로 표시. 투명도는 메뉴에서 0~1로 조절 (기본 0.5). |
| 공으로 텔레포트 | 현재 추적 중인 공 위치 위(기본 3 studs)로 캐릭터를 이동. |
| 공 스캔 | 최근 5초 동안 빠르게 움직인 작은 파트 목록을 F9 콘솔에 출력. 공 경로를 찾는 데 사용. |
| Fly | WASD(모바일은 조이스틱) + 카메라 방향. Space 위, LeftCtrl 아래. |
| 워크 스피드 / 점프력 | 매 프레임 값을 유지하고, 끄면 원래 값으로 복구. 게임이 JumpHeight를 쓰면 JumpPower를 높이로 환산해서 적용. |
| 무한 점프 | 공중에서도 점프 입력 시 다시 점프. |

## UI
메뉴는 [1xyoz-ui](https://github.com/1xyoz/1xyoz-ui) 라이브러리(`main.lua`)를 `HttpGet`으로 불러와서 `main` 탭에 그룹(Ball / Movement / Script)으로 넣음.
허브 등이 이미 1xyoz UI를 띄워 둔 상태면 그 창의 main 탭에 그룹만 추가하고, 종료 시 그 그룹만 제거함.
**공 고정**: 투구 중 `공 스캔`을 누르면 움직인 파트 이름이 목록에 들어가고, 고르면 그 이름의 파트만 공으로 추적함.
화면 왼쪽 위 `Toggle UI` 버튼이나 RightShift로 창을 숨기거나 보임. 다시 실행하면 이전 인스턴스가 먼저 정리됨.

참고: 현재 1xyoz-ui `main.lua`는 876번째 줄부터 중복된 꼬리 코드가 남아 있어서 그대로는 컴파일되지 않음
(`<eof> expected`). 이 스크립트는 첫 번째 `return Library`까지만 잘라서 불러오는 방식으로 우회함.

## 실행
```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/1xyoz/-/ccr-76cac1a2-v7epyf/BaseballHelper.lua"))()
```
raw 링크는 저장소가 **Public**일 때만 동작함. private이면 `404: Not Found`만 받아져서 아무것도 실행되지 않음.

## 던지기 전 위치 (자동 학습)
던지기 전에 위치를 표시하려면 게임이 투구 목표 위치를 공이 출발하기 전에 클라이언트로 보내야 함.
어느 RemoteEvent/값/파트가 그 데이터인지는 이 게임에서 아직 **확인되지 않음**. 그래서 런타임에 학습함:

1. 모든 RemoteEvent 인자, Vector3Value/CFrameValue 변경, 새로 생긴 파트 위치를 기록.
2. 투구가 끝나면(정밀 예측이 나온 투구) 릴리스 전 6초 동안 받은 벡터를 실제 홈플레이트 평면 통과 지점과 비교.
3. 같은 소스가 **연속 3번** 1.5 studs 이내로 맞고, 투구마다 값이 바뀌면(고정점 제외) 그 소스를 사용.
4. 찾은 키는 `BaseballHelper_pitchkey.txt`에 저장(실행기 writefile 지원 시)해서 다음 실행부터 바로 사용.

메뉴 **던지기 전 위치** 그룹: 학습 켜기/끄기, 표시 켜기/끄기, 상태, `학습 결과 복사`(클립보드), `학습 초기화`.
3번 넘게 투구를 받아도 "아직 못 찾음"이면, 게임이 목표를 미리 보내지 않거나 벡터가 아닌 형식(구역 번호 등)일 수 있음.
그때 `학습 결과 복사` 내용을 보내면 직접 분석 가능.

## 게임별 값 (현재 UNKNOWN)
이 게임의 공과 홈플레이트 경로는 아직 확인되지 않음. 그래서 기본값은 **자동 감지**:
작고(최대 3 studs) 둥근 형태이며 20 studs/s 이상으로 움직이고, 캐릭터에 속하지 않은 파트를 공으로 간주.
캐릭터 근처에서 빠르게 움직이는 다른 작은 파트가 있으면 잘못 잡을 수 있음.

정확하게 하려면 스크립트 맨 위 `CONFIG`를 채우면 됨:

1. 투구가 날아오는 중에 메뉴의 **공 스캔** 버튼을 누르고 F9 콘솔을 확인.
2. `maxSpeed`가 가장 크고 크기가 공 같은 항목의 전체 경로를 확인 (예: `Workspace.Something.Ball`).
   Dex Explorer로 같은 경로를 열어서 투구할 때마다 생성되는 파트인지, 항상 존재하는 파트인지 확인.
3. 항상 같은 경로에 있으면 `CONFIG.Ball.Path`, 매 투구마다 새로 생기면 `CONFIG.Ball.Name`에 이름만 입력.
4. (선택) Dex에서 홈플레이트 파트를 찾아 `CONFIG.Plate.Path`에 입력. 비워두면 내 캐릭터 위치를 평면 기준으로 사용하므로
   내가 타자일 때만 정확함. 예측 원이 실제 통과 지점보다 앞/뒤로 밀리면 `CONFIG.Plate.Offset`(studs)으로 보정.

## 예측 방식
최근 0.3초 동안의 공 위치를 축마다 2차식 `p(t) = c0 + c1·t + c2·t²`으로 최소제곱 피팅하고,
투구 시작 지점에서 홈플레이트 방향을 법선으로 하는 수직 평면과 만나는 시점을 구함. 물리 기반(중력),
트윈/CFrame 기반 모두 위치 변화만 보기 때문에 동작함. 3차 곡선 같은 변화구는 근사 오차가 있고,
공이 가까워질수록 정확해짐.

## 점검
- 실행기 전용 API는 사용하지 않음. `getgenv`, `gethui`, `require`(PlayerModule)는 있으면 쓰고 없으면 대체 경로를 사용.
- 수학 함수(피팅, 평면 교차, 화면 반지름, 점프 환산)는 Lua 5.5에서 합성 궤적으로 검증함. 실제 게임에서는 아직 검증 안 됨.

---

# WL2 Auto Farm (약한 유산 2 [돌 호흡], PlaceId 18337464872)

`WL2AutoFarm.lua`: 레벨에 맞는 퀘스트를 자동으로 받고 타깃 몹을 잡는 오토팜. 메뉴는 1xyoz-ui v2 `main` 탭.

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/1xyoz/-/ccr-f193a068-jl8ct7/WL2AutoFarm.lua"))()
```

- 퀘스트 표는 하드코딩 안 함: `Workspace.TalkNPC`의 QuestGiver NPC마다 `Modules.Items.GetItemInfo`로 NeedLVL/Target/NeedKill 등을 런타임에 읽음 (측정 시 40개, Lv 0 Weak Demons ~ Lv 1850 Gyomei).
- 퀘스트 수락 `Events.QuestTake:FireServer(npc, NeedKill, Reward, TargetName, QuestName)`, 공격 `Remotes.Attack:FireServer("M1", 툴, false)`.
- 메뉴: 오토팜, 범위(전체/일반 몹만), 퀘스트 수동 선택, 무기, 다른 퀘스트 자동 포기(기본 꺼짐), 무기 사라지면 리스폰, Anti-AFK, 이동 속도/뒤 거리/높이/공격 간격.
- 다른 퀘스트(온보딩 등)가 걸려 있으면 퀘스트 없이 레벨 맞는 몹을 잡음 (킬 XP).
- 확인됨(placeVersion 1688): 몹 공격·킬 XP (Lv 1→7). 레벨업 후 Combat 툴이 사라지는 경우가 있었고 리스폰으로 복구됨.
- 미확인: QuestTake 수락 경로(온보딩 퀘스트 때문에 아직 못 탐), 보스 퀘스트 전투, `Tanjiro` 퀘스트가 `Tanjiro (Water)` 모델과 맞는지.
