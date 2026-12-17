package ru.synergy.assist;

import android.content.Context;
import java.util.ArrayList;
import java.util.List;

/** Выбор ответа: сначала локальная база, затем ИИ. */
public class Engine {

    public static class Answer {
        public int[] idx = new int[0];
        public String text = null;
        public double conf = 0;
        public String source = "";
        public String reason = "";
    }

    public static String normalize(String s) {
        if (s == null) return "";
        StringBuilder b = new StringBuilder();
        for (char c : s.toLowerCase().toCharArray()) {
            b.append(Character.isLetterOrDigit(c) ? c : ' ');
        }
        return b.toString().trim().replaceAll("\\s+", " ");
    }

    static int indexOfText(String answer, List<String> options) {
        String a = normalize(answer);
        for (int i = 0; i < options.size(); i++) if (normalize(options.get(i)).equals(a)) return i;
        for (int i = 0; i < options.size(); i++) {
            String o = normalize(options.get(i));
            if (!o.isEmpty() && (a.contains(o) || o.contains(a))) return i;
        }
        return -1;
    }

    public static Answer resolve(Context c, ScreenReader.Q q) {
        String norm = normalize(q.text);
        String[] hit = Prefs.lookup(c, norm);
        if (hit != null && !hit[0].isEmpty()) {
            Answer a = new Answer();
            a.conf = Double.parseDouble(hit[1]);
            a.source = "база";
            if (q.options.isEmpty()) {
                a.text = hit[0];
            } else {
                List<Integer> idx = new ArrayList<>();
                for (String part : hit[0].split("\n")) {
                    int i = indexOfText(part, q.options);
                    if (i >= 0 && !idx.contains(i)) idx.add(i);
                }
                if (!idx.isEmpty()) { a.idx = new int[idx.size()]; for (int i = 0; i < idx.size(); i++) a.idx[i] = idx.get(i); }
            }
            if (a.text != null || a.idx.length > 0) return a;
        }
        String token = Prefs.token(c);
        Ai.Verdict v = Ai.ask(token, q.text, q.options, q.sort);
        if (v.error != null && !v.error.isEmpty()) return null;
        Answer a = new Answer();
        a.idx = v.idx; a.text = v.text; a.conf = v.conf;
        a.source = "ИИ"; a.reason = v.reason;
        String store = a.text != null ? a.text : join(a.idx, q.options);
        Prefs.put(c, norm, store, a.conf, "ai");
        return a;
    }

    static String join(int[] idx, List<String> options) {
        StringBuilder b = new StringBuilder();
        for (int i : idx) { if (b.length() > 0) b.append("\n"); b.append(options.get(i)); }
        return b.toString();
    }
}
