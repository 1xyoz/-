#include "bot.h"

#include <sys/stat.h>

#include <chrono>
#include <cstdio>
#include <fstream>
#include <sstream>

#include "crh/config_file.h"
#include "crh/korean.h"
#include "default_config.h"
#include "log.h"

namespace crh::android {
namespace {

double WallSeconds() {
    using namespace std::chrono;
    return duration<double>(steady_clock::now().time_since_epoch()).count();
}

std::optional<Vec2> ParsePoint(const ConfigFile& f, const std::string& key) {
    auto s = f.GetString(key);
    if (!s) return std::nullopt;
    float x = 0, y = 0;
    if (std::sscanf(s->c_str(), " %f , %f", &x, &y) != 2) return std::nullopt;
    return Vec2{x, y};
}

std::string Fmt1(double v) {
    char buf[32];
    std::snprintf(buf, sizeof(buf), "%.1f", v);
    return buf;
}

}  // namespace

// ---------------- JavaUi ----------------

bool JavaUi::Bind(JavaVM* vm, jclass cls) {
    vm_ = vm;
    cls_ = cls;
#ifdef __ANDROID__
    if (vm_->AttachCurrentThread(&env_, nullptr) != JNI_OK) return false;  // NDK jni.h: JNIEnv**
#else
    if (vm_->AttachCurrentThread(reinterpret_cast<void**>(&env_), nullptr) != JNI_OK) return false;
#endif
    log_ = env_->GetStaticMethodID(cls_, "onLog", "(ILjava/lang/String;)V");
    status_ = env_->GetStaticMethodID(cls_, "onStatus", "(Ljava/lang/String;)V");
    play_ = env_->GetStaticMethodID(cls_, "playCard", "(FFFF)I");
    tap_ = env_->GetStaticMethodID(cls_, "tap", "(FF)I");
    if (env_->ExceptionCheck()) env_->ExceptionClear();
    return log_ && status_ && play_ && tap_;
}

void JavaUi::Detach() {
    if (vm_ && env_) vm_->DetachCurrentThread();
    env_ = nullptr;
}

void JavaUi::Log(Level level, const std::string& msg) {
    CRH_LOGI("%s", msg.c_str());
    if (!env_) return;
    jstring s = env_->NewStringUTF(msg.c_str());
    env_->CallStaticVoidMethod(cls_, log_, static_cast<jint>(level), s);
    env_->DeleteLocalRef(s);
    if (env_->ExceptionCheck()) env_->ExceptionClear();
}

void JavaUi::Status(const std::string& text) {
    if (!env_) return;
    jstring s = env_->NewStringUTF(text.c_str());
    env_->CallStaticVoidMethod(cls_, status_, s);
    env_->DeleteLocalRef(s);
    if (env_->ExceptionCheck()) env_->ExceptionClear();
}

int JavaUi::PlayCard(float sx, float sy, float tx, float ty) {
    if (!env_) return kTapFailed;
    const jint r = env_->CallStaticIntMethod(cls_, play_, sx, sy, tx, ty);
    if (env_->ExceptionCheck()) {
        env_->ExceptionClear();
        return kTapFailed;
    }
    return r;
}

int JavaUi::Tap(float x, float y) {
    if (!env_) return kTapFailed;
    const jint r = env_->CallStaticIntMethod(cls_, tap_, x, y);
    if (env_->ExceptionCheck()) {
        env_->ExceptionClear();
        return kTapFailed;
    }
    return r;
}

bool ScreenMap::PlayReady() const {
    for (const auto& s : slots) {
        if (!s) return false;
    }
    return x0 && y0 && tileW && tileH && *tileW > 0 && *tileH > 0;
}

// ---------------- Bot ----------------

Bot& Bot::Instance() {
    static Bot bot;
    return bot;
}

void Bot::Start(JavaVM* vm, jclass overlay, std::string configPath, int screenW, int screenH) {
    if (started_.exchange(true)) return;
    vm_ = vm;
    overlay_ = overlay;
    configPath_ = std::move(configPath);
    screenW_ = screenW;
    screenH_ = screenH;
    thread_ = std::thread([this] { Run(); });
    thread_.detach();  // lives as long as the game process
}

void Bot::ErrorOnce(const std::string& code, const std::string& detail) {
    const std::string key = code + detail;
    const double now = WallSeconds();
    if (key == lastError_ && now - lastErrorWall_ < 10.0) return;
    lastError_ = key;
    lastErrorWall_ = now;
    ui_.Log(JavaUi::kError, code + " " + detail);
    ui_.Status("오류 " + code);
}

void Bot::LoadConfig() {
    struct stat st{};
    if (stat(configPath_.c_str(), &st) != 0) {
        std::ofstream out(configPath_);
        out << kDefaultConfig;
        out.close();
        ui_.Log(JavaUi::kInfo, "기본 설정 파일 생성: " + configPath_);
        if (stat(configPath_.c_str(), &st) != 0) {
            ErrorOnce("E01", "설정 파일을 만들 수 없음: " + configPath_);
            return;
        }
    }
    configMtime_ = static_cast<long>(st.st_mtime);
    std::ifstream in(configPath_);
    std::stringstream ss;
    ss << in.rdbuf();
    const ConfigFile cfg = ConfigFile::Parse(ss.str());
    for (const std::string& e : cfg.Errors()) ui_.Log(JavaUi::kError, "E01 " + e);

    dryRun_ = cfg.GetI64("bot.dryRun").value_or(1) != 0;
    requeue_ = cfg.GetI64("bot.requeue").value_or(1) != 0;
    tickMs_ = static_cast<int>(std::clamp<int64_t>(cfg.GetI64("bot.tickMs").value_or(50), 16, 500));

    policyCfg_ = PolicyConfig{};
    ApplyPolicyConfig(cfg, policyCfg_);
    phaseCfg_ = ElixirPhaseDetector::Settings{};
    if (auto v = cfg.GetDouble("rules.secondsPerElixir"); v && *v > 0.5 && *v < 10) phaseCfg_.secondsPerElixir = *v;
    if (auto v = cfg.GetDouble("rules.regulationSeconds"); v && *v > 0) phaseCfg_.regulationSeconds = *v;
    phase_.SetConfig(phaseCfg_);
    policy_ = std::make_unique<HogPolicy>(policyCfg_);

    std::vector<std::string> badKeys;
    offsets_ = GameOffsets::FromConfig(cfg, badKeys);
    for (const std::string& k : badKeys) ui_.Log(JavaUi::kError, "E02 값 형식 오류: " + k);
    missing_ = offsets_.MissingRequired();

    screen_ = ScreenMap{};
    for (int i = 0; i < 4; ++i) screen_.slots[i] = ParsePoint(cfg, "screen.slot" + std::to_string(i));
    if (auto s = cfg.GetString("screen.arena")) {
        float a = 0, b = 0, c = 0, d = 0;
        if (std::sscanf(s->c_str(), " %f , %f , %f , %f", &a, &b, &c, &d) == 4) {
            screen_.x0 = a; screen_.y0 = b; screen_.tileW = c; screen_.tileH = d;
        } else {
            ui_.Log(JavaUi::kError, "E02 값 형식 오류: screen.arena");
        }
    }
    screen_.okButton = ParsePoint(cfg, "screen.okButton");
    screen_.battleButton = ParsePoint(cfg, "screen.battleButton");

    module_.reset();
    moduleValid_ = false;
    reader_.reset();
    lastModuleTry_ = -1e9;
    ResetBattle();
    ui_.Log(JavaUi::kInfo, std::string("설정 불러옴") + (dryRun_ ? " (연습 모드: 터치 안 함)" : ""));
    if (!missing_.empty()) {
        std::string list;
        for (size_t i = 0; i < missing_.size(); ++i) list += (i ? ", " : "") + missing_[i];
        ErrorOnce("E20", "필수 오프셋 누락 " + std::to_string(missing_.size()) + "개: " + list);
    }
    if (!screen_.PlayReady() && !dryRun_) ErrorOnce("E30", "화면 좌표 미설정 (screen.slot0~3, screen.arena)");
}

void Bot::TryAttachModule() {
    const double now = WallSeconds();
    if (now - lastModuleTry_ < 2.0) return;
    lastModuleTry_ = now;
    module_ = FindModule(offsets_.moduleName);
    if (!module_) {
        ErrorOnce("E10", offsets_.moduleName + " 아직 로드 안 됨");
        return;
    }
    if (!offsets_.buildId) {
        ErrorOnce("E12", "빌드 ID 미설정. 측정값 offsets.buildId = " + module_->buildId +
                             " , offsets.imageSize = 0x" + [&] {
                                 char b[32];
                                 std::snprintf(b, sizeof(b), "%llx", static_cast<unsigned long long>(module_->imageSize));
                                 return std::string(b);
                             }());
        return;
    }
    if (*offsets_.buildId != module_->buildId ||
        (offsets_.imageSize && *offsets_.imageSize != module_->imageSize)) {
        ErrorOnce("E11", "빌드 ID 불일치. 설정 " + *offsets_.buildId + " / 실제 " + module_->buildId);
        return;
    }
    if (!SafeReadSelfTest()) {
        ErrorOnce("E13", "process_vm_readv 사용 불가");
        return;
    }
    if (!missing_.empty()) return;  // E20 already reported
    moduleValid_ = true;
    reader_ = std::make_unique<BattleReader>(*module_, offsets_, policyCfg_.arena);
    ui_.Log(JavaUi::kInfo, "libg.so 확인 완료, 전투 읽기 시작");
}

void Bot::ResetBattle() {
    opp_ = OpponentModel{};
    detector_.Reset();
    phase_.Reset();
    pending_.clear();
    if (policy_) policy_->Reset();
}

bool Bot::Execute(const Action& a, const BattleSnapshot& snap) {
    const std::string name(KoreanName(a.card));
    const auto slot = snap.hand.SlotOf(a.card);
    if (!slot) {
        ui_.Log(JavaUi::kWarn, name + " 손패에 없음 - 취소");
        return true;  // drop
    }
    if (snap.myElixir + 0.05f < static_cast<float>(Cost(a.card))) return false;  // keep waiting
    if (dryRun_) {
        ui_.Log(JavaUi::kAction, "[연습] " + name + " 소환 - " + a.reason);
        policy_->OnExecuted(a, snap.time);
        return true;
    }
    if (!screen_.PlayReady()) {
        ErrorOnce("E30", "화면 좌표 미설정");
        return true;
    }
    const Vec2 from = *screen_.slots[*slot];
    const Vec2 to = screen_.TileToPixel(a.tile);
    if (to.x < 0 || to.y < 0 || to.x > static_cast<float>(screenW_) || to.y > static_cast<float>(screenH_)) {
        ErrorOnce("E30", "목표 좌표가 화면 밖 (screen.arena 확인)");
        return true;
    }
    const int r = ui_.PlayCard(from.x, from.y, to.x, to.y);
    if (r == JavaUi::kTapBlockedByPanel) {
        ErrorOnce("E32", "패널이 " + name + " 소환 위치를 가림");
        return true;
    }
    if (r != JavaUi::kTapOk) {
        ErrorOnce("E31", name + " 터치 주입 실패");
        return true;
    }
    ui_.Log(JavaUi::kAction, name + " 소환 - " + a.reason);
    policy_->OnExecuted(a, snap.time);
    return true;
}

void Bot::BattleTick(BattleReader::Result& rr) {
    BattleSnapshot& snap = rr.snap;
    if (!inBattle_) {
        inBattle_ = true;
        ResetBattle();
        ui_.Log(JavaUi::kInfo, "전투 시작");
    }

    const auto ev = phase_.Update(snap.time, snap.myElixir,
                                  rr.hasMemoryRate ? std::optional<double>(rr.memoryRate) : std::nullopt);
    if (ev.phaseChanged) ui_.Log(JavaUi::kDetect, std::string(KoreanPhase(phase_.Phase())) + " 감지");
    if (ev.overtimeStarted) ui_.Log(JavaUi::kDetect, "서든데스 감지");
    snap.elixirPerSecond = rr.hasMemoryRate ? rr.memoryRate : phase_.Rate();

    std::vector<Card> championsGone;
    detector_.Update(snap, championsGone);
    for (Card c : championsGone) opp_.deck.OnChampionGone(c);
    opp_.Observe(snap);
    for (const PlayEvent& e : snap.enemyPlays) {
        ui_.Log(JavaUi::kDetect, std::string(KoreanName(e.card)) + " 감지 (" +
                                     std::string(KoreanLane(policyCfg_.arena.LaneOf(e.pos))) + ", 상대 엘릭서 약 " +
                                     Fmt1(opp_.elixir.Value()) + ")");
    }
    for (const std::string& n : reader_->TakeUnknownNames()) {
        ui_.Log(JavaUi::kWarn, "E40 알 수 없는 카드 이름: " + n + "  (alias." + n + " = <카드 영문명>)");
    }

    if (!pending_.empty()) {
        const Action& next = pending_.front();
        if (snap.time >= next.notBefore) {
            if (Execute(next, snap) || snap.time - next.notBefore > 2.0) pending_.pop_front();
        }
    } else {
        std::vector<Action> plan = policy_->Decide(snap, opp_);
        if (!plan.empty()) {
            pending_.assign(plan.begin(), plan.end());
            if (Execute(pending_.front(), snap)) pending_.pop_front();
        }
    }

    ui_.Status(std::string(KoreanPhase(phase_.Phase())) + (phase_.Overtime() ? " · 서든데스" : "") + " · 내 " +
               Fmt1(snap.myElixir) + " / 상대 " + Fmt1(opp_.elixir.Value()));
}

void Bot::IdleTick(double wallNow) {
    if (inBattle_) {
        inBattle_ = false;
        battleEndWall_ = wallNow;
        requeueStep_ = 0;
        ui_.Log(JavaUi::kInfo, "전투 종료");
    }
    ui_.Status("전투 대기");
    if (!requeue_ || dryRun_) return;
    // End screen -> OK, then Battle. Repeats every 15 s while no battle starts.
    const double since = wallNow - battleEndWall_;
    if (requeueStep_ == 0 && since > 4.0 && screen_.okButton) {
        ui_.Tap(screen_.okButton->x, screen_.okButton->y);
        requeueStep_ = 1;
    } else if (requeueStep_ <= 1 && since > 8.0 && screen_.battleButton) {
        if (ui_.Tap(screen_.battleButton->x, screen_.battleButton->y) == JavaUi::kTapOk) ui_.Log(JavaUi::kInfo, "다음 전투 시작 터치");
        requeueStep_ = 2;
    } else if (requeueStep_ == 2 && since > 23.0) {
        battleEndWall_ = wallNow - 4.5;  // retry the sequence
        requeueStep_ = 0;
    }
}

void Bot::Tick() {
    struct stat st{};
    if (reloadRequested_.exchange(false) ||
        (stat(configPath_.c_str(), &st) == 0 && static_cast<long>(st.st_mtime) != configMtime_)) {
        LoadConfig();
    }
    if (!autoFarm_) {
        ui_.Status("오토팜 꺼짐");
        return;
    }
    if (!moduleValid_) {
        TryAttachModule();
        return;
    }
    BattleReader::Result rr = reader_->Read();
    if (!rr.ok) {
        ErrorOnce(rr.errorCode, rr.detail);
        return;
    }
    if (rr.snap.inBattle) BattleTick(rr);
    else IdleTick(WallSeconds());
}

void Bot::Run() {
    if (!ui_.Bind(vm_, overlay_)) {
        CRH_LOGE("JavaUi bind failed");
        return;
    }
    ui_.Log(JavaUi::kInfo, "crhelper 시작");
    while (true) {
        Tick();
        std::this_thread::sleep_for(std::chrono::milliseconds(tickMs_));
    }
}

}  // namespace crh::android
