package ru.synergy.assist;

import android.graphics.Rect;
import android.view.accessibility.AccessibilityNodeInfo;
import java.util.ArrayList;
import java.util.List;

/** Разбор экрана: текст вопроса, варианты, поле ввода и кнопки. */
public class ScreenReader {

    public static class Item {
        public String text = "";
        public Rect rect = new Rect();
        public AccessibilityNodeInfo node;
        public boolean checkable, checked, clickable, editable;
        public String cls = "";
    }

    public static class Q {
        public String text = "";
        public String sort = "";
        public List<String> options = new ArrayList<>();
        public List<Item> optionItems = new ArrayList<>();
        public boolean isText = false;
        public boolean isMultiple = false;
        public String signature() { return text + "|" + String.join("|", options); }
    }

    public static List<Item> items(AccessibilityNodeInfo root) {
        List<Item> out = new ArrayList<>();
        if (root == null) return out;
        walk(root, out, 0);
        return out;
    }

    private static void walk(AccessibilityNodeInfo n, List<Item> out, int depth) {
        if (n == null || depth > 40 || out.size() > 900) return;
        CharSequence t = n.getText();
        CharSequence d = n.getContentDescription();
        String s = (t != null && t.length() > 0) ? t.toString() : (d != null ? d.toString() : "");
        s = s.trim();
        String cls = n.getClassName() == null ? "" : n.getClassName().toString();
        boolean editable = n.isEditable() || cls.contains("EditText");
        if (!s.isEmpty() || n.isCheckable() || editable || n.isClickable()) {
            Item it = new Item();
            it.text = s;
            it.node = n;
            it.checkable = n.isCheckable();
            it.checked = n.isChecked();
            it.clickable = n.isClickable();
            it.editable = editable;
            it.cls = cls;
            Rect r = new Rect();
            n.getBoundsInScreen(r);
            it.rect = r;
            out.add(it);
        }
        for (int i = 0; i < n.getChildCount(); i++) walk(n.getChild(i), out, depth + 1);
    }

    public static Q parse(List<Item> items) {
        Q q = new Q();

        // ---- вопрос ----
        Item label = null;
        Item qItem = null;
        for (Item it : items) if (it.text.equals("Вопрос:") || it.text.equals("Вопрос")) { label = it; break; }
        String[] skip = {"Внимание", "Тип ответа", "Введите ответ", "Составьте", "Пропустить", "Ответить"};
        if (label != null) {
            for (Item it : items) {
                if (it == label || it.text.isEmpty() || it.rect.top <= label.rect.bottom - 2) continue;
                if (it.checkable || it.editable) continue;
                boolean bad = false;
                for (String p : skip) if (it.text.startsWith(p)) bad = true;
                if (bad || it.text.length() < 5) continue;
                q.text = it.text;
                qItem = it;
                break;
            }
        }
        if (q.text.isEmpty()) {
            // запасной путь (нативное приложение без подписи «Вопрос:»): самый длинный текст
            String[] buttons = {"Ответить", "Пропустить", "Сдать тест", "Предыдущий", "Далее", "Назад"};
            Item best = null;
            for (Item it : items) {
                if (it.text.length() < 25 || it.checkable || it.clickable) continue;
                boolean isButton = false;
                for (String b : buttons) if (it.text.equals(b)) isButton = true;
                if (isButton) continue;
                if (it.text.startsWith("Вопрос") && it.text.length() < 20) continue;
                if (best == null || it.text.length() > best.text.length()) best = it;
            }
            if (best != null) { q.text = best.text; qItem = best; }
        }
        if (q.text.isEmpty()) return q;

        // ---- тип ответа ----
        String[] types = {"Одиночный выбор", "Множественный выбор", "Текстовый ответ", "Ввод ответа", "Сопоставление", "Последовательность"};
        for (Item it : items) {
            String fixed = fixLookalikes(it.text);
            for (String t : types) if (fixed.contains(t)) { if (q.sort.isEmpty() || it.text.length() < q.sort.length()) q.sort = fixed; }
        }
        // ---- варианты: сначала настоящие переключатели ----
        for (Item it : items) {
            if (it.checkable && !it.text.isEmpty()) {
                q.options.add(it.text);
                q.optionItems.add(it);
                if (it.cls.contains("CheckBox")) q.isMultiple = true;
            }
        }
        // ---- нативное приложение: варианты — кликабельные строки с текстом под вопросом ----
        if (q.options.isEmpty()) {
            String[] buttons = {"Ответить", "Пропустить", "Сдать тест", "Предыдущий", "Далее", "Назад",
                                "Выход", "Завершить", "Продолжить", "Начать", "Повторить"};
            int qTop = qItem != null ? qItem.rect.bottom : 0;
            for (Item it : items) {
                if (it.text.length() < 3 || it.text.length() > 200) continue;
                if (it.rect.top <= qTop) continue;
                boolean isButton = false;
                for (String b : buttons) if (it.text.equals(b)) isButton = true;
                if (isButton || it.text.equals(q.text)) continue;
                if (it.text.startsWith("Вопрос") || it.text.contains("Тип ответа")) continue;
                if (it.text.startsWith("Внимание")) continue;
                if (it.text.length() > 120 && !it.clickable) continue;   // длинные абзацы — не варианты
                if (!it.clickable && !it.checkable) continue;
                if (q.options.contains(it.text)) continue;
                q.options.add(it.text);
                q.optionItems.add(it);
            }
        }
        // ---- запасной путь: строки между «Тип ответа» и кнопкой «Ответить» ----
        if (q.options.isEmpty()) {
            int top = 0, bottom = Integer.MAX_VALUE;
            for (Item it : items) {
                if (fixLookalikes(it.text).contains("Тип ответа")) top = Math.max(top, it.rect.bottom);
                if (it.text.equals("Ответить") || it.text.equals("Сдать тест")) bottom = Math.min(bottom, it.rect.top);
            }
            for (Item it : items) {
                if (it.text.length() < 3 || it.rect.top <= top || it.rect.top >= bottom) continue;
                if (it.editable || it.text.equals("Ответить")) continue;
                boolean bad = false;
                for (String p : skip) if (it.text.startsWith(p)) bad = true;
                if (!bad && !q.options.contains(it.text)) { q.options.add(it.text); q.optionItems.add(it); }
            }
        }

        if (!q.sort.isEmpty()) q.isMultiple = q.isMultiple || q.sort.contains("Множественный");
        if (q.sort.isEmpty() && !q.options.isEmpty()) q.sort = q.isMultiple ? "Множественный выбор" : "Одиночный выбор";

        // ---- поле ввода ----
        for (Item it : items) if (it.editable) { q.isText = q.options.isEmpty(); break; }

        // «Текстовый ответ» с латинской «c» и подобные двойники
        if (q.options.isEmpty()) q.isText = q.isText || q.sort.contains("Текстовый") || q.sort.contains("Ввод ответа");
        return q;
    }

    public static String fixLookalikes(String s) {
        if (s == null) return "";
        return s.replace('c', 'с').replace('C', 'С').replace('a', 'а').replace('A', 'А')
                .replace('e', 'е').replace('E', 'Е').replace('o', 'о').replace('O', 'О')
                .replace('p', 'р').replace('P', 'Р').replace('x', 'х').replace('X', 'Х');
    }

    /** Клик по элементу или ближайшему кликабельному родителю. */
    public static boolean click(AccessibilityNodeInfo n) {
        AccessibilityNodeInfo cur = n;
        for (int i = 0; i < 8 && cur != null; i++) {
            if (cur.isClickable() && cur.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return true;
            cur = cur.getParent();
        }
        return false;
    }
}
