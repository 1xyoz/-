# ClashHog — 호그 2.6 인터널 오토팜 (Android, libg.so)

덱: (진화)해골 · (히어로)머스킷병 · (진화)대포 · 얼음 정령 · 파이어볼 · 통나무 · 얼음 골렘 · 호그 라이더

## 구성
| 경로 | 내용 |
|---|---|
| `engine/` | 순수 C++20 판단 엔진. 게임/OS 의존 없음 |
| `engine/src/opponent_model.cpp` | 상대 엘릭서 추적, 8장 덱 사이클 모델(손패 4 + 대기열 4, 챔피언 이탈/복귀, 거울 비용) |
| `engine/src/elixir_phase.cpp` | 1배/2배/3배 엘릭서 + 서든데스 감지. 메모리 값이 있으면 그것, 없으면 내 엘릭서 증가 속도로 측정 |
| `engine/src/hog_policy.cpp` | 호그 2.6 운영: 수비(대포 끌기, 머스킷 위치, 얼골 유도, 해골/정령), 파볼·통나무 가치 계산, 역공·헤비 투자 응징·상대 엘릭서 부족·카운터 사이클 아웃 호그, 엘릭서 낭비 방지, 오프닝 |
| `engine/src/play_detector.cpp` | 새로 생긴 상대 오브젝트 → 카드 사용 이벤트 (스포너 소환물 제외, 스커미 묶음 처리) |
| `android/src/` | 게임 프로세스 안에서 도는 `libcrhelper.so`: libg.so 찾기 + 빌드 ID 검증, 안전한 메모리 읽기, 전투 읽기, 봇 루프, JNI |
| `java/com/crhelper/Overlay.java` | 유리 패널 UI: 오토팜 토글 1개 + 상태줄 + 한국어 로그 박스, 설정 편집기, 오류 코드 도움말, 터치 주입 |
| `patch/patch_apk.py` | APK에 .so/.dex 넣고 런처 액티비티 onCreate에 `Overlay.start(this)` 한 줄 삽입, 정렬/서명 |

## 빌드
```bash
export ANDROID_NDK=~/Android/Sdk/ndk/27.2.12479018
export ANDROID_SDK=~/Android/Sdk
./build.sh                                  # libcrhelper.so + crhelper.dex
PATH="$ANDROID_SDK/build-tools/<버전>:$PATH" python3 patch/patch_apk.py base.apk \
    --so build-android/libcrhelper.so --dex build-java/crhelper.dex \
    --split split_config.arm64_v8a.apk --split split_config.xxhdpi.apk
adb install-multiple out/base-crhelper.apk out/split_config.*.apk
```
필요: NDK r26+, SDK platform 34, build-tools(d8/zipalign/apksigner), apktool, JDK, cmake + ninja. Windows는 Git Bash/WSL.

## 처음 실행 순서 (재설치 없이 앱 안에서 전부 수정)
1. 패널 ≡ 버튼 = 설정 편집기. 저장하면 바로 다시 불러옴. ⓘ 버튼 = 오류 코드 설명.
2. 오토팜 켜기 → 로그에 `E12` 와 측정된 `offsets.buildId`, `offsets.imageSize` 가 나옴 → 설정에 붙여넣기.
3. `E20` 에 나온 오프셋을 아래 방법으로 이 빌드에서 측정해서 채우기.
4. `bot.dryRun = 1` 상태로 전투: 로그에 `호그 라이더 감지`, `[연습] 대포 소환 - 대포로 끌기 (호그 라이더)` 처럼 판단만 나옴.
5. 화면 좌표(`screen.*`) 넣고 `bot.dryRun = 0`.

로그 예: `호그 라이더 감지 (왼쪽, 상대 엘릭서 약 2.4)` · `대포 소환 - 대포로 끌기 (호그 라이더)` · `2배 엘릭서 감지` · `서든데스 감지` · `호그 라이더 소환 - 상대 골렘 뒤에 투자 - 반대 라인 압박`

## 오프셋 찾는 법 (libg.so, arm64)
모든 값은 해당 빌드에서 직접 측정. 게임 업데이트 후엔 `E11` 이 뜨고 읽기가 꺼짐.
| 키 | 찾는 법 |
|---|---|
| `player.elixir` | 전투 중 메모리 스캐너로 "알 수 없는 값" → 엘릭서가 차면 증가, 카드 쓰면 감소로 좁히기. 정수면 10엘릭서일 때 값으로 스케일 결정 (`0x..:i32:<스케일>`) |
| `battle.localPlayer`, `battle.chain` | 엘릭서 주소의 소유 객체 시작을 찾고(Frida `MemoryAccessMonitor` / 하드웨어 와치포인트로 접근 명령의 base 레지스터), 포인터 스캔으로 libg.so 정적 주소까지 역추적. 체인은 전투 밖에서 0이 되어야 함 (로비에서 확인) |
| `player.hand`, `handStride` | 플레이어 객체 안에서 카드를 낼 때마다 정확히 한 칸씩 바뀌는 포인터 4개 배열 |
| `data.name` | 손패 포인터가 가리키는(또는 `handEntryData` 를 한 번 더 따라간) 카드 데이터 안의 문자열 포인터. 로그의 `E40` 이름으로 `alias.*` 매핑 |
| `battle.objectArray`, `objectCount` | 유닛 소환 시 1씩 늘고 죽으면 줄어드는 개수 + 같은 객체 안의 포인터 배열 |
| `obj.x`, `obj.y` | 걸어가는 유닛에서 계속 변하는 값 쌍. 스케일 = (오른쪽 공주 타워 x − 왼쪽 공주 타워 x) / 11 |
| `obj.owner`, `player.index` | 내 타워와 상대 타워에서 다른 값, 내 쪽 값이 `player.index` 와 같음 |
| `obj.hp` | 맞을 때 감소 |
| `battle.time` | 일정하게 증가하는 값. 스케일 = 증가량 / 실제 초 |
| `names.kingTower`, `names.princessTower` | 타워 객체의 `data.name` 문자열 |
| `screen.*` | `adb exec-out screencap -p > s.png` 로 손패 4칸 중심, 아레나 내 쪽 왼쪽 아래 모서리 픽셀과 타일 크기 측정 |

## 한계 (사실 그대로)
- 운영 수치(`policy.*`)는 일반적인 호그 2.6 운영 원칙에서 잡은 **미보정 시작값**. 영상을 직접 볼 수 없어서 랭커 영상 분석 값이 아님. 연습 모드 로그와 리플레이로 조정.
- 진화 해골/진화 대포/히어로 머스킷은 기본 카드로 취급. 진화 충전 사이클, 히어로 능력 타이밍은 게임 데이터가 없어 모델링 안 됨.
- 상대 카드 감지는 오브젝트 출현 기반(대체 경로). 상대 카드 명령을 직접 읽는 오프셋을 찾으면 그쪽이 정확함.
- 재서명된 APK를 게임/서버가 거부하는지는 미확인.
