#pragma once

// Error codes shown in the overlay log. Every one of them is fixable from the in-app config editor
// (no reinstall): edit, save, and the bot reloads.
namespace crh::android {

inline constexpr const char* kErrorHelp =
    "E01 설정 파일 문법 오류 - 표시된 줄의 key = value 형식 확인\n"
    "E02 설정 값 형식 오류 - 표시된 키의 숫자/필드 형식(0x10:i32:1000) 확인\n"
    "E10 libg.so 를 찾지 못함 - 게임 로딩 후 자동 재시도. 계속되면 offsets.module 확인\n"
    "E11 빌드 ID 불일치 - 게임이 업데이트됨. 새 빌드에서 오프셋 다시 측정 후 offsets.buildId 갱신\n"
    "E12 빌드 ID 미설정 - 로그에 나온 측정값을 offsets.buildId 에 넣고 그 빌드에서 잰 오프셋 입력\n"
    "E13 메모리 안전 읽기 불가 - 이 기기/프로세스에서 process_vm_readv 사용 불가\n"
    "E20 필수 오프셋 누락 - 로그에 나온 키들을 채워야 전투 읽기가 켜짐\n"
    "E21 포인터 체인 읽기 실패 - 해당 단계 오프셋이 이 빌드와 안 맞음\n"
    "E22 읽은 값이 비정상 - 필드 오프셋/타입/스케일 확인\n"
    "E30 화면 좌표 미설정 - screen.slot0~3, screen.arena 입력\n"
    "E31 터치 주입 실패 - 로그의 예외 메시지 확인\n"
    "E32 패널이 터치 위치를 가림 - 패널을 옮기거나 왼쪽으로 밀어 접기\n"
    "E40 알 수 없는 카드 이름 - alias.<내부이름> = <카드 영문명> 추가\n";

}  // namespace crh::android
