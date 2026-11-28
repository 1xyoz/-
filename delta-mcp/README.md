# delta-mcp

Delta 실행기용 MCP 서버. AI 클라이언트(Claude Code, Claude Desktop 등)가 실행 중인 Roblox 클라이언트 안에서
Luau 코드를 실행하고, 인스턴스 트리/프로퍼티를 읽고, 리모트를 찾고, 스크립트를 디컴파일하고, 출력 로그를 볼 수 있게 함.

```
AI 클라이언트 ──stdio(MCP)── delta-mcp (Node, PC) ──HTTP long-poll── delta_mcp_client.lua (Delta 안, Roblox)
```

실행기 쪽 스크립트가 서버로 접속하는 구조(서버가 실행기로 접속하지 않음). 그래서 Delta가 폰에 있어도
PC의 LAN 주소로 접속하면 됨. WebSocket 없이 `request`(UNC) 하나만 있으면 동작함.

## 폰만 쓰기 (Android, PC 없음)
서버를 무료 클라우드(Render)에 올리고, Claude는 "커스텀 커넥터"로, Delta는 HTTPS로 같은 서버에 접속함.
```
Claude 앱 ──HTTPS /mcp/<토큰>── delta-mcp (Render) ──HTTPS long-poll── Delta (폰)
```
1. 폰 브라우저로 https://render.com 가입 (GitHub 계정으로 로그인하면 저장소 연결이 쉬움).
2. **New → Web Service** → 저장소 `1xyoz/-` 선택 후 아래처럼 입력:
   - Branch: `ccr-ae416451-m7nwzb`
   - Root Directory: `delta-mcp`
   - Build Command: `npm install && npm run build`
   - Start Command: `node dist/index.js`
   - Instance Type: Free
   - Environment Variables: `DELTA_MCP_TRANSPORT` = `http`, `DELTA_MCP_TOKEN` = 직접 정한 토큰(영문/숫자/`_`/`-`, 8자 이상)
3. 배포가 끝나면 주소가 나옴: `https://<이름>.onrender.com`. 브라우저로 열어서 `delta-mcp`가 보이면 정상.
4. **폰 브라우저로 claude.ai** 접속(앱이 아니라 웹. 커넥터 추가는 웹/데스크톱에서만 됨) → 설정 → 커넥터 →
   커스텀 커넥터 추가 → URL: `https://<이름>.onrender.com/mcp/<토큰>`
5. Claude 앱에서 새 대화 → "bridge_info 보여줘" → 나온 로더 줄을 Delta에서 실행.
6. "execute로 `return game.PlaceId` 실행해줘"로 확인.

주의:
- URL 안의 토큰이 비밀번호 역할. 커넥터 URL을 남에게 보여주지 말 것.
- Render 무료는 15분 동안 요청이 없으면 잠들고, 깨어나는 데 1분 정도 걸림. Delta가 접속해 있는 동안은 poll 때문에 안 잠듦.
  잠든 뒤 첫 요청이 실패하면 1분 뒤 다시 시키면 됨. 잠들면 서버 메모리(로그 등)는 초기화되고, 켜져 있던 Delta 스크립트는 자동으로 다시 접속함.
- Claude 무료 플랜은 커스텀 커넥터 1개까지(Claude 도움말 기준).

## 빌드 (PC)
Node 20 이상.
```bash
cd delta-mcp
npm install
npm run build
```
결과: `dist/index.js` (MCP 서버). `client/delta_mcp_client.lua`는 서버가 `/client.lua`로 그대로 서빙함.

## MCP 클라이언트에 등록
토큰을 고정해 두는 게 좋음. 안 정하면 서버가 시작할 때마다 새 토큰을 만들어서, 매번 로더를 다시 실행해야 함.

Claude Code:
```bash
claude mcp add delta-mcp --env DELTA_MCP_TOKEN=원하는토큰_8자이상 -- node C:/path/to/delta-mcp/dist/index.js
```

Claude Desktop (`claude_desktop_config.json`):
```json
{
  "mcpServers": {
    "delta-mcp": {
      "command": "node",
      "args": ["C:/path/to/delta-mcp/dist/index.js"],
      "env": { "DELTA_MCP_TOKEN": "원하는토큰_8자이상" }
    }
  }
}
```

## Delta에서 연결
1. AI에게 `bridge_info`를 호출하게 하거나, 서버 stderr 로그의 `loader:` 줄을 확인.
2. 그 줄을 Delta에서 실행:
   ```lua
   loadstring(game:HttpGet("http://192.168.0.10:28650/client.lua?t=토큰"))()
   ```
   - Roblox가 같은 PC에서 돌면 `127.0.0.1`.
   - 폰(Android/iOS Delta)이면 PC의 LAN IP. 같은 Wi-Fi여야 하고, Windows 방화벽에서 포트를 열어야 함:
     `netsh advfirewall firewall add rule name="delta-mcp" dir=in action=allow protocol=TCP localport=28650`
3. F9 콘솔에 `[DeltaMCP] connected to ... as <id>`가 뜨면 연결됨. `list_clients`에 플레이어/PlaceId/실행기 이름과
   실행기 함수 목록(`capabilities`)이 나옴.

다시 실행하면 이전 인스턴스가 먼저 정리됨. 수동 종료: `getgenv().__DeltaMCP.Stop()`.
`HttpGet`이 막혀 있으면 `client/delta_mcp_client.lua`를 직접 붙여넣고 맨 위 `CONFIG.Url`, `CONFIG.Token`을 채우면 됨.

## MCP 도구
| 도구 | 설명 |
|---|---|
| `bridge_info` | 리슨 주소, 붙여넣을 로더 줄 |
| `list_clients` | 접속한 실행기: 플레이어, PlaceId/JobId, 실행기 이름/버전, 존재하는 실행기 함수 |
| `execute` | Luau 실행. `return` 값을 직렬화해서 반환(Instance는 경로, Vector3/CFrame/Color3 등은 성분), 해당 청크의 `print`/`warn` 출력 캡처, 에러는 줄 번호 + traceback |
| `get_children` | 인스턴스 자식 트리 (Name, ClassName, 자식 수), 깊이/노드 수 제한 |
| `get_properties` | 프로퍼티 읽기. 이름을 안 주면 클래스별 기본 목록 + Attributes + CollectionService 태그. 못 읽은 이름은 `unreadable`에 따로 표시 |
| `find_instances` | 이름 부분 일치(대소문자 무시) / ClassName / IsA로 검색 |
| `list_remotes` | RemoteEvent / UnreliableRemoteEvent / RemoteFunction (옵션: Bindable 포함) |
| `decompile_script` | 실행기의 `decompile`로 디컴파일. 없으면 명확히 실패 |
| `get_logs` | LogService.MessageOut 전체 출력(모든 스크립트). `since_seq`로 새 줄만 |

경로 형식: `"Workspace.Map.Part"`, `"game.ReplicatedStorage.Remotes"`, 이름에 점이 있으면 배열 `["Workspace","Ball.Thing"]`.
첫 구간 단축어: `LocalPlayer`, `Character`, `Camera`, 서비스 이름(`GetService`로도 찾음).
`client_id`를 안 주면 가장 최근에 활동한 연결된 실행기를 사용.

## 환경 변수
| 변수 | 기본값 | 의미 |
|---|---|---|
| `DELTA_MCP_TRANSPORT` | `stdio` | `stdio`: AI 클라이언트가 이 프로그램을 직접 실행(PC). `http`: 같은 포트의 `/mcp/<토큰>`에서 MCP 제공(클라우드/커넥터) |
| `DELTA_MCP_TOKEN` | 시작 시 랜덤 생성 | 실행기 인증 토큰 (`[A-Za-z0-9_-]`, 8~128자) |
| `DELTA_MCP_HOST` | `0.0.0.0` | 리슨 주소. PC에서만 쓰면 `127.0.0.1`로 제한 가능 |
| `DELTA_MCP_PORT` | `PORT` 또는 `28650` | 포트 (호스팅이 주는 `PORT`를 자동 사용) |
| `DELTA_MCP_PUBLIC_URL` | (없음) | 클라이언트에 넣을 주소를 강제. 없으면 요청이 들어온 주소를 사용(프록시의 `X-Forwarded-Proto: https` 반영) |
| `DELTA_MCP_POLL_HOLD_MS` | `10000` | 대기 중인 poll을 잡고 있는 시간 |
| `DELTA_MCP_STALE_GRACE_MS` | `20000` | poll이 이만큼(+hold) 없으면 연결 끊김으로 처리 |
| `DELTA_MCP_TIMEOUT_MS` | `30000` | 도구 기본 타임아웃 |
| `DELTA_MCP_MAX_LOGS` | `2000` | 클라이언트당 보관 로그 줄 수 |
| `DELTA_MCP_MAX_TEXT` | `100000` | 도구 응답 최대 글자 수 |

모든 요청은 토큰 필요(헤더 `X-MCP-Token` 또는 `?t=`). 토큰이 틀리면 401, 클라이언트는 멈춤.

## 프로토콜 (직접 클라이언트를 만들 때)
- `POST /hello {info}` → `{clientId}`
- `POST /poll {clientId, logs[], ack[]}` → 명령이 생기면 즉시, 아니면 hold 시간 후 `{commands: [{id, op, args}]}`.
  `ack`에는 직전 poll 응답에서 받은 명령 id를 넣음. 응답이 유실돼서 ack되지 않은 명령은 서버가 다시 보냄.
- `POST /result {clientId, id, ok, result | error, traceback?, output?}`
- `POST /bye {clientId}` → 대기 중인 명령은 즉시 "disconnected" 에러로 끝남.
- 서버가 모르는 `clientId`면 410 → 클라이언트가 `/hello`부터 다시.

## 검증 상태
- 서버: TypeScript 빌드 통과.
- stdio 모드 40개, http 모드 43개 테스트 통과 (http 모드는 MCP SDK의 HTTP 클라이언트로 `/mcp/<토큰>`에 접속해서 같은 시나리오 실행).
- 클라이언트 + 서버 end-to-end: 클라이언트를 Lua 5.1에서 Roblox 스텁 환경(인스턴스 트리, HttpService, LogService, task 스케줄러,
  `request`는 실제 HTTP)으로 실행하고, MCP SDK 클라이언트로 모든 도구를 호출하는 테스트 39개 통과. 유실된 poll 응답 재전송,
  중복 결과 무시, `/bye`, 연결 끊김 감지, 잘못된 토큰/Host 헤더 거부 포함.
- **실제 Delta/Roblox에서는 아직 검증 안 됨.** 확인이 필요한 부분:
  - Delta의 `request`가 `http://`(암호화 없음) 사설 IP로 요청을 보내는지 (PC 방식). Render 방식은 HTTPS라 해당 없음.
  - Render에 실제 배포와 Claude 커넥터 연결은 아직 안 해 봄.
  - Delta의 `request`가 10초 long-poll을 끊지 않고 기다리는지. 연결이 자꾸 끊기면 `DELTA_MCP_POLL_HOLD_MS=3000` 정도로 줄이면 됨.
  - `decompile`, `gethiddenproperty` 존재 여부는 `list_clients`의 `capabilities`로 확인.

## 제한
- `execute`는 별도 스레드에서 돌고, 타임아웃되면 `task.cancel`로 취소함. 하지만 yield 없이 도는 무한 루프는 게임 전체를 멈추게 하고 취소도 안 됨.
- `execute` 코드 첫 줄 앞에 `local print, warn = ...;`가 붙음(줄 번호는 그대로). 코드 최상위에서 `...`을 쓰면 캡처용 함수가 들어옴.
- 출력 캡처는 그 청크에서 직접 부른 `print`/`warn`만 해당. 다른 스크립트 출력은 `get_logs`로 봄.
