#pragma once
#include <jni.h>

#include <atomic>
#include <deque>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <thread>

#include "battle_reader.h"
#include "crh/elixir_phase.h"
#include "crh/hog_policy.h"
#include "crh/opponent_model.h"
#include "crh/play_detector.h"

namespace crh::android {

// Calls into com.crhelper.Overlay (static methods). Only used on the bot thread.
class JavaUi {
public:
    enum Level { kInfo = 0, kAction = 1, kDetect = 2, kWarn = 3, kError = 4 };
    enum TapResult { kTapOk = 0, kTapBlockedByPanel = 1, kTapFailed = 2 };

    bool Bind(JavaVM* vm, jclass overlayGlobalRef);
    void Log(Level level, const std::string& msg);
    void Status(const std::string& text);
    int PlayCard(float sx, float sy, float tx, float ty);
    int Tap(float x, float y);
    void Detach();

private:
    JNIEnv* env_ = nullptr;
    JavaVM* vm_ = nullptr;
    jclass cls_ = nullptr;
    jmethodID log_ = nullptr, status_ = nullptr, play_ = nullptr, tap_ = nullptr;
};

struct ScreenMap {
    std::optional<Vec2> slots[4];
    std::optional<float> x0, y0, tileW, tileH;
    std::optional<Vec2> okButton, battleButton;

    bool PlayReady() const;
    Vec2 TileToPixel(Vec2 tile) const { return {*x0 + tile.x * *tileW, *y0 - tile.y * *tileH}; }
};

class Bot {
public:
    static Bot& Instance();

    void Start(JavaVM* vm, jclass overlay, std::string configPath, int screenW, int screenH);
    void SetAutoFarm(bool on) { autoFarm_ = on; }
    void RequestReload() { reloadRequested_ = true; }

private:
    void Run();
    void LoadConfig();
    void TryAttachModule();
    void Tick();
    void BattleTick(BattleReader::Result& rr);
    void IdleTick(double wallNow);
    bool Execute(const Action& a, const BattleSnapshot& snap);
    void ErrorOnce(const std::string& code, const std::string& detail);
    void ResetBattle();

    JavaVM* vm_ = nullptr;
    jclass overlay_ = nullptr;
    JavaUi ui_;
    std::string configPath_;
    int screenW_ = 0, screenH_ = 0;
    std::atomic<bool> started_{false};
    std::atomic<bool> autoFarm_{false};
    std::atomic<bool> reloadRequested_{true};
    std::thread thread_;

    // Everything below is owned by the bot thread.
    long configMtime_ = 0;
    bool dryRun_ = true;
    bool requeue_ = true;
    int tickMs_ = 50;
    PolicyConfig policyCfg_;
    ElixirPhaseDetector::Settings phaseCfg_;
    GameOffsets offsets_;
    std::vector<std::string> missing_;
    ScreenMap screen_;
    std::optional<ModuleInfo> module_;
    bool moduleValid_ = false;
    std::unique_ptr<BattleReader> reader_;
    std::unique_ptr<HogPolicy> policy_;
    OpponentModel opp_;
    PlayDetector detector_;
    ElixirPhaseDetector phase_;
    std::deque<Action> pending_;
    bool inBattle_ = false;
    double battleEndWall_ = 0.0;
    int requeueStep_ = 0;
    std::string lastError_;
    double lastErrorWall_ = -1e9;
    double lastModuleTry_ = -1e9;
};

}  // namespace crh::android
