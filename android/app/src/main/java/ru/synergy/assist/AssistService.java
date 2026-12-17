package ru.synergy.assist;

import android.accessibilityservice.AccessibilityService;
import android.accessibilityservice.AccessibilityServiceInfo;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.view.accessibility.AccessibilityEvent;
import android.view.accessibility.AccessibilityNodeInfo;
import java.util.ArrayList;
import java.util.List;

/** Служба доступа: читает вопрос на экране и показывает подсказку. */
public class AssistService extends AccessibilityService {

    private final Handler handler = new Handler(Looper.getMainLooper());
    private Overlay overlay;
    private String lastSignature = "";
    private boolean busy = false;
    private ScreenReader.Q current;
    private Engine.Answer currentAnswer;

    @Override protected void onServiceConnected() {
        super.onServiceConnected();
        AccessibilityServiceInfo info = getServiceInfo();
        if (info != null) {
            info.eventTypes = AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED
                    | AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED;
            info.feedbackType = AccessibilityServiceInfo.FEEDBACK_GENERIC;
            info.notificationTimeout = 300;
            info.flags = AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS;
            setServiceInfo(info);
        }
        overlay = new Overlay(this);
        overlay.setActions(this::chooseSuggested, this::pressAnswer, () -> { });
    }

    @Override public void onAccessibilityEvent(AccessibilityEvent event) {
        if (event == null) return;
        // Работаем только в выбранном приложении (например, «Синергия ЛМС»).
        String target = Prefs.targetPkg(this);
        if (!target.isEmpty()) {
            CharSequence pkg = event.getPackageName();
            if (pkg == null || !target.equals(pkg.toString())) {
                if (overlay != null) overlay.hide();
                lastSignature = "";
                handler.removeCallbacksAndMessages(null);
                return;
            }
        }
        handler.removeCallbacksAndMessages(null);
        handler.postDelayed(this::analyze, 550);
    }

    @Override public void onInterrupt() { }

    private void analyze() {
        AccessibilityNodeInfo root = getRootInActiveWindow();
        if (root == null) return;
        String target = Prefs.targetPkg(this);
        CharSequence rpkg = root.getPackageName();
        if (!target.isEmpty() && (rpkg == null || !target.equals(rpkg.toString()))) return;
        List<ScreenReader.Item> items = ScreenReader.items(root);
        ScreenReader.Q q = ScreenReader.parse(items);
        if (q.text.isEmpty() || q.text.length() < 8) return;
        if (q.signature().equals(lastSignature)) return;
        lastSignature = q.signature();
        current = q;
        currentAnswer = null;
        StringBuilder d = new StringBuilder();
        d.append("Вопрос: ").append(q.text.length() > 80 ? q.text.substring(0, 80) + "…" : q.text);
        d.append("\nТип: ").append(q.sort.isEmpty() ? "не распознан" : q.sort);
        d.append("\nВариантов: ").append(q.options.size());
        d.append(q.isText ? "\nПоле ввода: да" : "");
        int shown = 0;
        for (ScreenReader.Item it : items) {
            if (it.text.isEmpty() || shown++ >= 6) continue;
            d.append("\n• ").append(it.text.length() > 45 ? it.text.substring(0, 45) + "…" : it.text);
        }
        Prefs.setDiag(getApplicationContext(), d.toString());
        if (overlay != null) overlay.showQuestion(q.text);

        new Thread(() -> {
            Engine.Answer a = Engine.resolve(getApplicationContext(), q);
            handler.post(() -> {
                busy = false;
                if (!q.signature().equals(lastSignature)) return;
                currentAnswer = a;
                if (a == null) {
                    if (overlay != null) overlay.showMessage("ИИ не ответил — нажми «Ответить» сам");
                    return;
                }
                String text;
                if (q.options.isEmpty()) text = a.text == null ? "?" : a.text;
                else {
                    StringBuilder b = new StringBuilder();
                    for (int i : a.idx) {
                        if (b.length() > 0) b.append("\n");
                        b.append(i + 1).append(". ").append(q.options.get(i));
                    }
                    text = b.toString();
                }
                String meta = a.source + " · " + Math.round(a.conf * 100) + "%";
                if (overlay != null) overlay.showAnswer(text, meta, !q.options.isEmpty(), q.options.isEmpty());
                Prefs.setLast(getApplicationContext(), q.text, text);
                if (Prefs.auto(getApplicationContext()) && a.conf >= 0.6) autoAnswer(a);
            });
        }).start();
        busy = true;
    }

    /** Авто: отметить варианты, нажать «Ответить». */
    private void autoAnswer(Engine.Answer a) {
        handler.postDelayed(() -> {
            chooseSuggested();
            handler.postDelayed(this::pressAnswer, 700);
        }, 800);
    }

    private void chooseSuggested() {
        if (current == null || currentAnswer == null) return;
        ScreenReader.Q fresh = ScreenReader.parse(ScreenReader.items(getRootInActiveWindow()));
        if (current.options.isEmpty()) return;
        List<Integer> wanted = new ArrayList<>();
        for (int i : currentAnswer.idx) wanted.add(i);
        for (int i = 0; i < current.options.size() && i < fresh.options.size(); i++) {
            String opt = current.options.get(i);
            for (int w : wanted) {
                if (w == i && Engine.normalize(opt).equals(Engine.normalize(fresh.options.get(i)))) {
                    ScreenReader.click(fresh.optionItems.get(i).node);
                }
            }
        }
    }

    private void pressAnswer() {
        ScreenReader.Q fresh = ScreenReader.parse(ScreenReader.items(getRootInActiveWindow()));
        if (fresh.isText && currentAnswer != null && currentAnswer.text != null) {
            for (ScreenReader.Item it : ScreenReader.items(getRootInActiveWindow())) {
                if (it.editable) {
                    Bundle args = new Bundle();
                    args.putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, currentAnswer.text);
                    it.node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args);
                    break;
                }
            }
        }
        for (ScreenReader.Item it : ScreenReader.items(getRootInActiveWindow())) {
            if (it.text.equals("Ответить") || it.text.equals("Ответить ")) { ScreenReader.click(it.node); return; }
        }
    }
}
