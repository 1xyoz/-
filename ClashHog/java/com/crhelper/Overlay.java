package com.crhelper;

import android.app.Activity;
import android.app.AlertDialog;
import android.app.Dialog;
import android.app.Instrumentation;
import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.Rect;
import android.graphics.RectF;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.text.SpannableStringBuilder;
import android.text.Spanned;
import android.text.style.ForegroundColorSpan;
import android.util.DisplayMetrics;
import android.util.Log;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.view.Window;
import android.view.WindowManager;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.text.SimpleDateFormat;
import java.util.ArrayDeque;
import java.util.Date;
import java.util.Locale;

/**
 * In-game glass panel: one Auto Farm toggle, a status line and a Korean log box.
 * Entry point: Overlay.start(activity), called from the game's main activity onCreate (smali patch).
 */
public final class Overlay {
    private static final String TAG = "crhelper";
    private static final int MAX_LOG_LINES = 200;

    private static final Handler MAIN = new Handler(Looper.getMainLooper());
    private static Overlay instance;

    private final Activity activity;
    private final File configFile;
    private final float density;
    private Dialog panel;
    private View content;
    private TextView railCollapse;
    private TextView statusView;
    private TextView logView;
    private ScrollView logScroll;
    private boolean collapsed;
    private final ArrayDeque<CharSequence> lines = new ArrayDeque<>();
    private final Rect panelRect = new Rect();

    // ---------------- entry ----------------

    public static void start(final Activity activity) {
        if (instance != null) return;
        try {
            System.loadLibrary("crhelper");
        } catch (Throwable t) {
            Log.e(TAG, "loadLibrary failed", t);
            return;
        }
        instance = new Overlay(activity);
        activity.getWindow().getDecorView().post(new Runnable() {
            @Override public void run() { instance.show(); }
        });
    }

    private Overlay(Activity activity) {
        this.activity = activity;
        this.density = activity.getResources().getDisplayMetrics().density;
        File dir = activity.getExternalFilesDir(null);
        if (dir == null) dir = activity.getFilesDir();
        this.configFile = new File(dir, "crhelper.cfg");
    }

    // ---------------- native ----------------

    private static native void nativeStart(String configPath, int screenW, int screenH);
    private static native void nativeSetAutoFarm(boolean on);
    private static native void nativeReloadConfig();
    private static native String nativeDefaultConfig();
    private static native String nativeErrorHelp();

    // Called from the native bot thread.
    static void onLog(final int level, final String msg) {
        final Overlay o = instance;
        if (o == null) return;
        MAIN.post(new Runnable() { @Override public void run() { o.appendLog(level, msg); } });
    }

    static void onStatus(final String text) {
        final Overlay o = instance;
        if (o == null) return;
        MAIN.post(new Runnable() { @Override public void run() { if (o.statusView != null) o.statusView.setText(text); } });
    }

    /** 0 = ok, 1 = blocked by the panel, 2 = injection failed. Must not run on the main thread. */
    static int playCard(float sx, float sy, float tx, float ty) {
        final Overlay o = instance;
        if (o == null) return 2;
        if (o.covers(sx, sy) || o.covers(tx, ty)) return 1;
        try {
            Instrumentation inst = new Instrumentation();
            tapWith(inst, sx, sy);
            SystemClock.sleep(90);
            tapWith(inst, tx, ty);
            return 0;
        } catch (Throwable t) {
            onLog(4, "E31 " + t.getClass().getSimpleName() + ": " + t.getMessage());
            return 2;
        }
    }

    static int tap(float x, float y) {
        final Overlay o = instance;
        if (o == null) return 2;
        if (o.covers(x, y)) return 1;
        try {
            tapWith(new Instrumentation(), x, y);
            return 0;
        } catch (Throwable t) {
            onLog(4, "E31 " + t.getClass().getSimpleName() + ": " + t.getMessage());
            return 2;
        }
    }

    private static void tapWith(Instrumentation inst, float x, float y) {
        long down = SystemClock.uptimeMillis();
        MotionEvent ev = MotionEvent.obtain(down, down, MotionEvent.ACTION_DOWN, x, y, 0);
        inst.sendPointerSync(ev);
        ev.recycle();
        SystemClock.sleep(35);
        ev = MotionEvent.obtain(down, SystemClock.uptimeMillis(), MotionEvent.ACTION_UP, x, y, 0);
        inst.sendPointerSync(ev);
        ev.recycle();
    }

    private boolean covers(float x, float y) {
        synchronized (panelRect) {
            return panelRect.contains((int) x, (int) y);
        }
    }

    // ---------------- UI ----------------

    private int dp(float v) { return Math.round(v * density); }

    private static GradientDrawable rounded(int fill, float radiusPx, int stroke, int strokeW) {
        GradientDrawable g = new GradientDrawable();
        g.setColor(fill);
        g.setCornerRadius(radiusPx);
        if (strokeW > 0) g.setStroke(strokeW, stroke);
        return g;
    }

    private TextView text(String s, float sp, int color, boolean bold) {
        TextView t = new TextView(activity);
        t.setText(s);
        t.setTextSize(sp);
        t.setTextColor(color);
        if (bold) t.setTypeface(Typeface.DEFAULT_BOLD);
        return t;
    }

    private void show() {
        boolean blur = false;
        WindowManager wm = activity.getWindowManager();
        if (Build.VERSION.SDK_INT >= 31) blur = wm.isCrossWindowBlurEnabled();

        LinearLayout root = new LinearLayout(activity);
        root.setOrientation(LinearLayout.HORIZONTAL);
        root.setPadding(dp(10), dp(10), dp(14), dp(10));

        // Rail: settings / collapse / info
        LinearLayout rail = new LinearLayout(activity);
        rail.setOrientation(LinearLayout.VERTICAL);
        rail.setGravity(Gravity.CENTER_HORIZONTAL);
        rail.setPadding(0, dp(10), 0, dp(10));
        rail.setBackground(rounded(0x33FFFFFF, dp(22), 0x26FFFFFF, dp(1)));
        TextView railSettings = railButton("≡", 0xFF5AA2FF);
        railCollapse = railButton("‹", 0xFFEDEFF3);
        TextView railInfo = railButton("i", 0xFFEDEFF3);
        rail.addView(railSettings);
        rail.addView(railCollapse);
        rail.addView(railInfo);
        root.addView(rail, new LinearLayout.LayoutParams(dp(44), ViewGroup.LayoutParams.WRAP_CONTENT));

        LinearLayout col = new LinearLayout(activity);
        col.setOrientation(LinearLayout.VERTICAL);
        col.setPadding(dp(12), 0, 0, 0);
        content = col;

        TextView tab = text("오토팜", 13, 0xFFF4F5F7, true);
        tab.setPadding(dp(16), dp(5), dp(16), dp(5));
        tab.setBackground(rounded(0x40FFFFFF, dp(16), 0, 0));
        LinearLayout.LayoutParams tabLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        tabLp.bottomMargin = dp(8);
        col.addView(tab, tabLp);

        LinearLayout card = new LinearLayout(activity);
        card.setOrientation(LinearLayout.VERTICAL);
        card.setPadding(dp(16), dp(14), dp(16), dp(12));
        card.setBackground(rounded(0x2EFFFFFF, dp(22), 0x2BFFFFFF, dp(1)));

        LinearLayout row = new LinearLayout(activity);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        LinearLayout labels = new LinearLayout(activity);
        labels.setOrientation(LinearLayout.VERTICAL);
        labels.addView(text("오토 팜", 16, 0xFFF7F8FA, true));
        labels.addView(text("자동 전투 · 끝나면 다음 전투 자동 시작", 11.5f, 0xB3EDEFF3, false));
        row.addView(labels, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));
        final PillSwitch toggle = new PillSwitch(activity);
        toggle.setListener(new PillSwitch.Listener() {
            @Override public void onChanged(boolean on) {
                nativeSetAutoFarm(on);
                appendLog(0, on ? "오토팜 켜짐" : "오토팜 꺼짐");
            }
        });
        row.addView(toggle, new LinearLayout.LayoutParams(dp(52), dp(30)));
        card.addView(row);

        statusView = text("오토팜 꺼짐", 11.5f, 0xCCEDEFF3, false);
        statusView.setPadding(0, dp(10), 0, dp(8));
        card.addView(statusView);

        logView = text("", 11.5f, 0xFFE6E8EC, false);
        logView.setTypeface(Typeface.MONOSPACE);
        logView.setLineSpacing(0, 1.12f);
        logScroll = new ScrollView(activity);
        logScroll.setPadding(dp(10), dp(8), dp(10), dp(8));
        logScroll.setBackground(rounded(0x40101318, dp(14), 0x1FFFFFFF, dp(1)));
        logScroll.addView(logView);
        card.addView(logScroll, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(170)));

        TextView hint = text("위아래로 이동 · 왼쪽으로 밀어 접기", 10.5f, 0x99EDEFF3, false);
        hint.setPadding(0, dp(8), 0, 0);
        card.addView(hint);
        col.addView(card, new LinearLayout.LayoutParams(dp(290), ViewGroup.LayoutParams.WRAP_CONTENT));
        root.addView(col);

        panel = new Dialog(activity);
        panel.requestWindowFeature(Window.FEATURE_NO_TITLE);
        panel.setContentView(root);
        panel.setCancelable(false);
        Window w = panel.getWindow();
        w.setBackgroundDrawable(rounded(blur ? 0x7A5C616C : 0xD9454A55, dp(28), 0x33FFFFFF, dp(1)));
        if (blur && Build.VERSION.SDK_INT >= 31) w.setBackgroundBlurRadius(dp(28));
        w.clearFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND);
        w.addFlags(WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
                | WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL
                | WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS);
        WindowManager.LayoutParams lp = w.getAttributes();
        lp.gravity = Gravity.TOP | Gravity.START;
        lp.x = dp(12);
        lp.y = dp(120);
        lp.width = ViewGroup.LayoutParams.WRAP_CONTENT;
        lp.height = ViewGroup.LayoutParams.WRAP_CONTENT;
        w.setAttributes(lp);

        DragHandler drag = new DragHandler();
        tab.setOnTouchListener(drag);
        hint.setOnTouchListener(drag);
        statusView.setOnTouchListener(drag);

        railCollapse.setOnClickListener(new View.OnClickListener() {
            @Override public void onClick(View v) { setCollapsed(!collapsed); }
        });
        railSettings.setOnClickListener(new View.OnClickListener() {
            @Override public void onClick(View v) { openEditor(); }
        });
        railInfo.setOnClickListener(new View.OnClickListener() {
            @Override public void onClick(View v) {
                new AlertDialog.Builder(activity).setTitle("오류 코드").setMessage(nativeErrorHelp())
                        .setPositiveButton("닫기", null).show();
            }
        });
        root.addOnLayoutChangeListener(new View.OnLayoutChangeListener() {
            @Override public void onLayoutChange(View v, int l, int t, int r, int b, int ol, int ot, int or, int ob) {
                updatePanelRect();
            }
        });

        panel.show();
        int[] size = screenSize();
        nativeStart(configFile.getAbsolutePath(), size[0], size[1]);
        appendLog(0, "패널 준비됨 · 설정: " + configFile.getAbsolutePath());
    }

    private TextView railButton(String glyph, int color) {
        TextView t = text(glyph, 18, color, true);
        t.setGravity(Gravity.CENTER);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(dp(36), dp(40));
        t.setLayoutParams(lp);
        return t;
    }

    private int[] screenSize() {
        if (Build.VERSION.SDK_INT >= 30) {
            Rect b = activity.getWindowManager().getCurrentWindowMetrics().getBounds();
            return new int[] {b.width(), b.height()};
        }
        DisplayMetrics m = new DisplayMetrics();
        activity.getWindowManager().getDefaultDisplay().getRealMetrics(m);
        return new int[] {m.widthPixels, m.heightPixels};
    }

    private void updatePanelRect() {
        if (panel == null || !panel.isShowing()) return;
        View decor = panel.getWindow().getDecorView();
        int[] loc = new int[2];
        decor.getLocationOnScreen(loc);
        synchronized (panelRect) {
            panelRect.set(loc[0], loc[1], loc[0] + decor.getWidth(), loc[1] + decor.getHeight());
        }
    }

    private void setCollapsed(boolean c) {
        collapsed = c;
        content.setVisibility(c ? View.GONE : View.VISIBLE);
        railCollapse.setText(c ? "›" : "‹");
        content.post(new Runnable() { @Override public void run() { updatePanelRect(); } });
    }

    private final class DragHandler implements View.OnTouchListener {
        private float downX, downY;
        private int startY, startX;

        @Override public boolean onTouch(View v, MotionEvent e) {
            WindowManager.LayoutParams lp = panel.getWindow().getAttributes();
            switch (e.getActionMasked()) {
                case MotionEvent.ACTION_DOWN:
                    downX = e.getRawX();
                    downY = e.getRawY();
                    startX = lp.x;
                    startY = lp.y;
                    return true;
                case MotionEvent.ACTION_MOVE:
                    lp.y = startY + Math.round(e.getRawY() - downY);
                    lp.x = Math.max(0, startX + Math.round(Math.max(0, e.getRawX() - downX)));
                    panel.getWindow().setAttributes(lp);
                    return true;
                case MotionEvent.ACTION_UP:
                    if (e.getRawX() - downX < -dp(80)) {
                        lp.x = startX;
                        panel.getWindow().setAttributes(lp);
                        setCollapsed(true);
                    }
                    updatePanelRect();
                    return true;
                default:
                    return false;
            }
        }
    }

    private void appendLog(int level, String msg) {
        if (logView == null) return;
        int color;
        switch (level) {
            case 1: color = 0xFF9CC3FF; break;  // 소환
            case 2: color = 0xFFFFD27A; break;  // 감지
            case 3: color = 0xFFFFB067; break;  // 경고
            case 4: color = 0xFFFF7A7A; break;  // 오류
            default: color = 0xFFE6E8EC;
        }
        String stamp = new SimpleDateFormat("mm:ss", Locale.US).format(new Date());
        SpannableStringBuilder line = new SpannableStringBuilder();
        line.append(stamp).append("  ");
        line.setSpan(new ForegroundColorSpan(0x80EDEFF3), 0, line.length(), Spanned.SPAN_EXCLUSIVE_EXCLUSIVE);
        int start = line.length();
        line.append(msg);
        line.setSpan(new ForegroundColorSpan(color), start, line.length(), Spanned.SPAN_EXCLUSIVE_EXCLUSIVE);
        lines.addLast(line);
        while (lines.size() > MAX_LOG_LINES) lines.removeFirst();
        SpannableStringBuilder all = new SpannableStringBuilder();
        for (CharSequence l : lines) {
            if (all.length() > 0) all.append('\n');
            all.append(l);
        }
        logView.setText(all);
        logScroll.post(new Runnable() { @Override public void run() { logScroll.fullScroll(View.FOCUS_DOWN); } });
    }

    // ---------------- config editor (fix error codes without reinstalling) ----------------

    private void openEditor() {
        final EditText edit = new EditText(activity);
        edit.setTypeface(Typeface.MONOSPACE);
        edit.setTextSize(12);
        edit.setHorizontallyScrolling(true);
        edit.setGravity(Gravity.TOP | Gravity.START);
        edit.setText(readConfig());
        FrameLayout box = new FrameLayout(activity);
        box.setPadding(dp(12), dp(8), dp(12), 0);
        box.addView(edit, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(360)));
        new AlertDialog.Builder(activity)
                .setTitle("설정 (저장하면 바로 적용)")
                .setView(box)
                .setPositiveButton("저장", (d, which) -> {
                    if (writeConfig(edit.getText().toString())) {
                        nativeReloadConfig();
                        appendLog(0, "설정 저장됨 · 다시 불러오는 중");
                    }
                })
                .setNeutralButton("기본값", (d, which) -> {
                    if (writeConfig(nativeDefaultConfig())) {
                        nativeReloadConfig();
                        appendLog(3, "설정을 기본값으로 되돌림");
                    }
                })
                .setNegativeButton("취소", null)
                .show();
    }

    private String readConfig() {
        if (!configFile.exists()) return nativeDefaultConfig();
        try (FileInputStream in = new FileInputStream(configFile)) {
            byte[] buf = new byte[(int) Math.min(configFile.length(), 1 << 20)];
            int n = 0;
            while (n < buf.length) {
                int r = in.read(buf, n, buf.length - n);
                if (r < 0) break;
                n += r;
            }
            return new String(buf, 0, n, StandardCharsets.UTF_8);
        } catch (IOException e) {
            appendLog(4, "E01 설정 읽기 실패: " + e.getMessage());
            return nativeDefaultConfig();
        }
    }

    private boolean writeConfig(String text) {
        File tmp = new File(configFile.getPath() + ".tmp");
        try (FileOutputStream out = new FileOutputStream(tmp)) {
            out.write(text.getBytes(StandardCharsets.UTF_8));
        } catch (IOException e) {
            appendLog(4, "E01 설정 저장 실패: " + e.getMessage());
            return false;
        }
        if (!tmp.renameTo(configFile)) {
            appendLog(4, "E01 설정 파일 교체 실패");
            return false;
        }
        return true;
    }

    // ---------------- pill switch ----------------

    static final class PillSwitch extends View {
        interface Listener { void onChanged(boolean on); }

        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final RectF rect = new RectF();
        private boolean on;
        private float pos;  // 0 = off, 1 = on (animated)
        private Listener listener;

        PillSwitch(Context c) {
            super(c);
            setOnClickListener(new OnClickListener() {
                @Override public void onClick(View v) { setOn(!on); }
            });
        }

        void setListener(Listener l) { listener = l; }

        void setOn(boolean v) {
            if (v == on) return;
            on = v;
            if (listener != null) listener.onChanged(on);
            postInvalidateOnAnimation();
        }

        @Override protected void onDraw(Canvas canvas) {
            float target = on ? 1f : 0f;
            pos += (target - pos) * 0.35f;
            if (Math.abs(target - pos) < 0.01f) pos = target;
            float w = getWidth(), h = getHeight(), r = h / 2f;
            rect.set(0, 0, w, h);
            paint.setColor(blend(0x59FFFFFF, 0xFF4C8DFF, pos));
            canvas.drawRoundRect(rect, r, r, paint);
            float inset = h * 0.1f;
            float tr = r - inset;
            float cx = inset + tr + (w - 2 * (inset + tr)) * pos;
            paint.setColor(Color.WHITE);
            canvas.drawCircle(cx, r, tr, paint);
            if (pos != target) postInvalidateOnAnimation();
        }

        private static int blend(int a, int b, float t) {
            int aa = (a >>> 24), ar = (a >> 16) & 255, ag = (a >> 8) & 255, ab = a & 255;
            int ba = (b >>> 24), br = (b >> 16) & 255, bg = (b >> 8) & 255, bb = b & 255;
            return ((int) (aa + (ba - aa) * t) << 24) | ((int) (ar + (br - ar) * t) << 16)
                    | ((int) (ag + (bg - ag) * t) << 8) | (int) (ab + (bb - ab) * t);
        }
    }
}
