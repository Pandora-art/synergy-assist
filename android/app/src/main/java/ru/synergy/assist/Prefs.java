package ru.synergy.assist;

import android.content.Context;
import android.content.SharedPreferences;
import org.json.JSONObject;

/** Настройки и локальная база ответов (вопрос -> ответ). */
public class Prefs {
    private static SharedPreferences sp(Context c) {
        return c.getSharedPreferences("synergy_assist", Context.MODE_PRIVATE);
    }
    public static String token(Context c) { return sp(c).getString("token", ""); }
    public static void setToken(Context c, String t) { sp(c).edit().putString("token", t).apply(); }
    public static String targetPkg(Context c) { return sp(c).getString("targetPkg", ""); }
    public static void setTargetPkg(Context c, String p) { sp(c).edit().putString("targetPkg", p).apply(); }
    public static String targetLabel(Context c) { return sp(c).getString("targetLabel", ""); }
    public static void setTargetLabel(Context c, String p) { sp(c).edit().putString("targetLabel", p).apply(); }

    public static boolean auto(Context c) { return sp(c).getBoolean("auto", false); }
    public static void setAuto(Context c, boolean v) { sp(c).edit().putBoolean("auto", v).apply(); }

    public static JSONObject cache(Context c) {
        try { return new JSONObject(sp(c).getString("cache", "{}")); }
        catch (Exception e) { return new JSONObject(); }
    }
    public static String[] lookup(Context c, String norm) {
        JSONObject j = cache(c).optJSONObject(norm);
        if (j == null) return null;
        return new String[]{ j.optString("a", ""), String.valueOf(j.optDouble("c", 0.9)), j.optString("s", "база") };
    }
    public static void put(Context c, String norm, String answer, double conf, String source) {
        try {
            JSONObject j = cache(c);
            JSONObject v = new JSONObject();
            v.put("a", answer).put("c", conf).put("s", source);
            j.put(norm, v);
            if (j.length() > 800) {                       // не раздуваем хранилище
                JSONObject slim = new JSONObject();
                java.util.Iterator<String> it = j.keys();
                int i = 0;
                while (it.hasNext() && i++ < 200) { String k = it.next(); slim.put(k, j.get(k)); }
                j = slim;
            }
            sp(c).edit().putString("cache", j.toString()).apply();
        } catch (Exception ignored) { }
    }
    public static int count(Context c) { return cache(c).length(); }

    public static void setLast(Context c, String q, String a) {
        sp(c).edit().putString("last", q.length() > 60 ? q.substring(0, 60) + "…" : q).putString("lastA", a).apply();
    }
    public static void setDiag(Context c, String d) { sp(c).edit().putString("diag", d).apply(); }
    public static String getDiag(Context c) { return sp(c).getString("diag", ""); }

    public static String getLast(Context c) {
        String q = sp(c).getString("last", "");
        String a = sp(c).getString("lastA", "");
        return q.isEmpty() ? "" : (q + "  →  " + a.replace("\n", "; "));
    }
}
