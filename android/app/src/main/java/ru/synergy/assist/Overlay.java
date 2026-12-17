package ru.synergy.assist;

import android.content.Context;
import android.graphics.Color;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;

/** Плавающая подсказка поверх теста. */
public class Overlay {
    public interface Action { void run(); }

    private final Context ctx;
    private final WindowManager wm;
    private LinearLayout root;
    private TextView question, answer, meta;
    private Button chooseBtn, pressBtn;
    private Action onChoose, onPress, onHide;
    private boolean shown;

    public Overlay(Context c) {
        this.ctx = c;
        this.wm = (WindowManager) c.getSystemService(Context.WINDOW_SERVICE);
    }

    private int dp(int v) {
        return (int) TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, ctx.getResources().getDisplayMetrics());
    }

    public void setActions(Action choose, Action press, Action hide) {
        onChoose = choose; onPress = press; onHide = hide;
    }

    public void build() {
        if (root != null) return;
        root = new LinearLayout(ctx);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(dp(14), dp(10), dp(14), dp(12));
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(Color.parseColor("#F2181818"));
        bg.setCornerRadius(dp(16));
        bg.setStroke(dp(1), Color.parseColor("#33FFFFFF"));
        root.setBackground(bg);
        root.setElevation(dp(8));

        LinearLayout head = new LinearLayout(ctx);
        head.setOrientation(LinearLayout.HORIZONTAL);
        head.setGravity(Gravity.CENTER_VERTICAL);
        TextView title = new TextView(ctx);
        title.setText("Synergy Assist");
        title.setTextColor(Color.parseColor("#9AE6B4"));
        title.setTextSize(12);
        title.setTypeface(null, android.graphics.Typeface.BOLD);
        head.addView(title, new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1));
        TextView close = new TextView(ctx);
        close.setText("✕");
        close.setTextColor(Color.parseColor("#AAAAAA"));
        close.setTextSize(16);
        close.setPadding(dp(8), 0, dp(4), 0);
        close.setOnClickListener(v -> hide());
        head.addView(close);
        root.addView(head);

        question = new TextView(ctx);
        question.setTextColor(Color.WHITE);
        question.setTextSize(13);
        question.setPadding(0, dp(6), 0, dp(4));
        root.addView(question);

        answer = new TextView(ctx);
        answer.setTextColor(Color.parseColor("#B9F6CA"));
        answer.setTextSize(15);
        answer.setTypeface(null, android.graphics.Typeface.BOLD);
        answer.setPadding(0, dp(4), 0, dp(4));
        root.addView(answer);

        meta = new TextView(ctx);
        meta.setTextColor(Color.parseColor("#9E9E9E"));
        meta.setTextSize(10);
        root.addView(meta);

        LinearLayout btns = new LinearLayout(ctx);
        btns.setOrientation(LinearLayout.HORIZONTAL);
        btns.setPadding(0, dp(8), 0, 0);
        chooseBtn = smallButton("Выбрать");
        chooseBtn.setOnClickListener(v -> { if (onChoose != null) onChoose.run(); });
        pressBtn = smallButton("Ответить");
        pressBtn.setOnClickListener(v -> { if (onPress != null) onPress.run(); });
        Button hideBtn = smallButton("Скрыть");
        hideBtn.setOnClickListener(v -> hide());
        btns.addView(chooseBtn);
        btns.addView(pressBtn);
        btns.addView(hideBtn);
        root.addView(btns);

        // перетаскивание за любую точку панели
        root.setOnTouchListener(new View.OnTouchListener() {
            float dx, dy;
            int x0, y0;
            @Override public boolean onTouch(View v, MotionEvent e) {
                WindowManager.LayoutParams p = (WindowManager.LayoutParams) root.getLayoutParams();
                switch (e.getAction()) {
                    case MotionEvent.ACTION_DOWN:
                        dx = e.getRawX(); dy = e.getRawY(); x0 = p.x; y0 = p.y; return true;
                    case MotionEvent.ACTION_MOVE:
                        p.x = x0 + (int) (e.getRawX() - dx);
                        p.y = y0 + (int) (e.getRawY() - dy);
                        wm.updateViewLayout(root, p);
                        return true;
                }
                return false;
            }
        });
    }

    private Button smallButton(String s) {
        Button b = new Button(ctx);
        b.setText(s);
        b.setTextSize(11);
        b.setAllCaps(false);
        b.setPadding(dp(10), dp(4), dp(10), dp(4));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.rightMargin = dp(6);
        b.setLayoutParams(lp);
        return b;
    }

    public void showQuestion(String q) {
        build();
        question.setText(q);
        answer.setText("…");
        meta.setText("");
        chooseBtn.setVisibility(View.GONE);
        pressBtn.setVisibility(View.GONE);
        show();
    }

    public void showAnswer(String text, String metaText, boolean hasChoice, boolean hasText) {
        build();
        answer.setText(text);
        meta.setText(metaText);
        chooseBtn.setVisibility(hasChoice ? View.VISIBLE : View.GONE);
        pressBtn.setVisibility(View.VISIBLE);
        show();
    }

    public void showMessage(String text) {
        build();
        answer.setText(text);
        meta.setText("");
        chooseBtn.setVisibility(View.GONE);
        pressBtn.setVisibility(View.GONE);
        show();
    }

    public void show() {
        if (root == null) return;
        if (shown) return;
        WindowManager.LayoutParams p = new WindowManager.LayoutParams(
                dp(300), WindowManager.LayoutParams.WRAP_CONTENT,
                Build.VERSION.SDK_INT >= 26 ? WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
                        : WindowManager.LayoutParams.TYPE_PHONE,
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
                        | WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
                android.graphics.PixelFormat.TRANSLUCENT);
        p.gravity = Gravity.TOP | Gravity.START;
        p.x = dp(12);
        p.y = dp(120);
        try { wm.addView(root, p); shown = true; } catch (Exception ignored) { }
    }

    public void hide() {
        if (root != null && shown) {
            try { wm.removeView(root); } catch (Exception ignored) { }
            shown = false;
        }
    }
}
