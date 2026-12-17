package ru.synergy.assist;

import org.json.JSONArray;
import org.json.JSONObject;
import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.util.List;

/** Запрос к MASS AI (DeepSeek) через шлюз dsh.mass-ai.ru. */
public class Ai {
    static final String BASE = "https://dsh.mass-ai.ru/api/llm/anthropic/v1/messages";

    public static class Verdict {
        public int[] idx = new int[0];
        public String text = null;
        public double conf = 0;
        public String reason = "";
        public String error = "";
    }

    public static Verdict ask(String token, String question, List<String> options, String sort) {
        Verdict v = new Verdict();
        if (token == null || token.isEmpty()) { v.error = "нет токена"; return v; }
        boolean multiple = sort != null && sort.contains("Множественный");
        boolean text = options.isEmpty();
        String rule;
        if (text) {
            rule = "Ответ вводят словом или короткой фразой. Если в вопросе пропуск («…», «___») — верни ТОЛЬКО " +
                   "пропущенное слово в нужной форме. JSON: {\"answer\": \"<текст>\", \"confidence\": 0..1, \"reason\": \"кратко\"}";
        } else if (multiple) {
            rule = "Правильных вариантов НЕСКОЛЬКО: верни все верные. JSON: {\"answers\": [<номера>], \"confidence\": 0..1, \"reason\": \"кратко\"}";
        } else {
            rule = "Выбери единственный верный вариант. JSON: {\"answer\": <номер>, \"confidence\": 0..1, \"reason\": \"кратко\"}";
        }
        String sys = "Ты эксперт по социальной работе, дефектологии и законам РФ. Отвечай сразу, без рассуждений. " +
                     rule + " Отвечай ТОЛЬКО JSON, без пояснений вокруг.";
        StringBuilder u = new StringBuilder("Вопрос: ").append(question);
        if (!text) {
            u.append("\nТип: ").append(sort == null ? "" : sort).append("\nВарианты:\n");
            for (int i = 0; i < options.size(); i++) u.append(i + 1).append(") ").append(options.get(i)).append("\n");
        }
        u.append("\nВерни JSON.");
        String content = post(token, sys, u.toString());
        if (content == null) { v.error = "нет ответа сети"; return v; }
        String json = extractJson(content);
        try {
            JSONObject o = new JSONObject(json);
            v.conf = o.optDouble("confidence", 0.6);
            v.reason = o.optString("reason", "");
            if (text) {
                String a = o.optString("answer", "").trim();
                if (a.isEmpty()) { v.error = "пустой ответ"; return v; }
                v.text = a;
            } else {
                java.util.ArrayList<Integer> nums = new java.util.ArrayList<>();
                JSONArray arr = o.optJSONArray("answers");
                if (arr != null) for (int i = 0; i < arr.length(); i++) nums.add(arr.optInt(i));
                else if (o.has("answer")) nums.add(o.optInt("answer"));
                java.util.TreeSet<Integer> set = new java.util.TreeSet<>();
                for (int n : nums) if (n >= 1 && n <= options.size()) set.add(n - 1);
                if (!multiple && set.size() > 1) set = new java.util.TreeSet<>(set.headSet(set.first() + 1));
                v.idx = new int[set.size()];
                int i = 0; for (int n : set) v.idx[i++] = n;
                if (v.idx.length == 0) { v.error = "номер вне диапазона: " + json; return v; }
            }
        } catch (Exception e) { v.error = "JSON: " + json; }
        return v;
    }

    /** Достаём объект JSON из ответа модели (иногда вокруг текст или блок рассуждений). */
    static String extractJson(String s) {
        int a = s.indexOf('{'), b = s.lastIndexOf('}');
        if (a >= 0 && b > a) return s.substring(a, b + 1);
        return s;
    }

    static String post(String token, String sys, String user) {
        HttpURLConnection c = null;
        try {
            JSONObject body = new JSONObject();
            body.put("model", "deepseek-flash");
            body.put("max_tokens", 3000);
            JSONObject thinking = new JSONObject();
            thinking.put("type", "disabled");
            body.put("thinking", thinking);
            body.put("system", sys);
            JSONArray msgs = new JSONArray();
            JSONObject m = new JSONObject();
            m.put("role", "user");
            m.put("content", user);
            msgs.put(m);
            body.put("messages", msgs);

            URL url = new URL(BASE);
            c = (HttpURLConnection) url.openConnection();
            c.setRequestMethod("POST");
            c.setConnectTimeout(15000);
            c.setReadTimeout(90000);
            c.setRequestProperty("content-type", "application/json");
            c.setRequestProperty("x-api-key", token);
            c.setDoOutput(true);
            OutputStream os = c.getOutputStream();
            os.write(body.toString().getBytes("UTF-8"));
            os.close();
            if (c.getResponseCode() != 200) return null;
            BufferedReader r = new BufferedReader(new InputStreamReader(c.getInputStream(), "UTF-8"));
            StringBuilder sb = new StringBuilder();
            String line;
            while ((line = r.readLine()) != null) sb.append(line);
            r.close();
            JSONObject resp = new JSONObject(sb.toString());
            JSONArray blocks = resp.optJSONArray("content");
            if (blocks == null) return null;
            StringBuilder text = new StringBuilder();
            StringBuilder think = new StringBuilder();
            for (int i = 0; i < blocks.length(); i++) {
                JSONObject b = blocks.optJSONObject(i);
                if (b == null) continue;
                if ("text".equals(b.optString("type"))) text.append(b.optString("text", ""));
                else if ("thinking".equals(b.optString("type"))) think.append(b.optString("thinking", ""));
            }
            return text.length() > 0 ? text.toString() : think.toString();
        } catch (Exception e) {
            return null;
        } finally {
            if (c != null) c.disconnect();
        }
    }
}
