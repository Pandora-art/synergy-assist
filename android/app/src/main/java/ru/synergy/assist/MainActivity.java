package ru.synergy.assist;

import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.graphics.Color;
import android.net.Uri;
import android.os.Bundle;
import android.provider.Settings;
import android.text.InputType;
import android.view.Gravity;
import android.view.View;
import android.widget.Button;
import android.widget.CheckBox;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

public class MainActivity extends Activity {

    private TextView status;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        int p = dp(20);
        ScrollView scroll = new ScrollView(this);
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setPadding(p, p, p, p);

        TextView title = new TextView(this);
        title.setText("Synergy Assist");
        title.setTextSize(24);
        title.setTypeface(null, android.graphics.Typeface.BOLD);
        box.addView(title);

        TextView sub = new TextView(this);
        sub.setText("Подсказка к тестам Synergy: читает вопрос на экране и предлагает ответ. Ответ нажимаете вы.");
        sub.setTextSize(13);
        sub.setPadding(0, dp(6), 0, dp(18));
        box.addView(sub);

        box.addView(header("1. Доступ к экрану"));
        box.addView(note("Включите службу «Synergy Assist» в списке. Без неё приложение не видит вопрос."));
        Button acc = button("Открыть настройки доступа");
        acc.setOnClickListener(v -> startActivity(new Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)));
        box.addView(acc);

        box.addView(header("Приложение для подсказок"));
        box.addView(note("Подсказка будет появляться только поверх выбранного приложения. Сейчас на телефоне его может ещё не быть — выберите «Все приложения», установите ЛМС и вернитесь сюда."));
        final android.widget.Spinner spinner = new android.widget.Spinner(this);
        final java.util.List<String> labels = new java.util.ArrayList<>();
        final java.util.List<String> pkgs = new java.util.ArrayList<>();
        labels.add("Все приложения"); pkgs.add("");
        try {
            android.content.pm.PackageManager pm = getPackageManager();
            Intent q = new Intent(Intent.ACTION_MAIN, null);
            q.addCategory(Intent.CATEGORY_LAUNCHER);
            java.util.List<android.content.pm.ResolveInfo> apps = pm.queryIntentActivities(q, 0);
            java.util.Collections.sort(apps, (r1, r2) -> String.valueOf(r1.loadLabel(pm)).compareToIgnoreCase(String.valueOf(r2.loadLabel(pm))));
            for (android.content.pm.ResolveInfo ri : apps) {
                String label = String.valueOf(ri.loadLabel(pm));
                String pkg = ri.activityInfo.packageName;
                if (pkg.equals(getPackageName())) continue;
                labels.add(label + "  (" + pkg + ")");
                pkgs.add(pkg);
            }
        } catch (Exception ignored) { }
        android.widget.ArrayAdapter<String> adapter = new android.widget.ArrayAdapter<>(this,
                android.R.layout.simple_spinner_item, labels);
        adapter.setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item);
        spinner.setAdapter(adapter);
        String cur = Prefs.targetPkg(this);
        // при первом запуске сами привязываемся к приложению ЛМС, если оно установлено
        if (cur.isEmpty()) {
            for (int i = 1; i < labels.size(); i++) {
                String l = labels.get(i).toLowerCase();
                if (l.contains("синерг") || l.contains("synergy") || l.contains("лмс") || l.contains("lms")) {
                    cur = pkgs.get(i);
                    Prefs.setTargetPkg(this, cur);
                    Prefs.setTargetLabel(this, labels.get(i));
                    break;
                }
            }
        }
        int sel = 0;
        for (int i = 0; i < pkgs.size(); i++) if (pkgs.get(i).equals(cur)) sel = i;
        spinner.setSelection(sel);
        spinner.setOnItemSelectedListener(new android.widget.AdapterView.OnItemSelectedListener() {
            @Override public void onItemSelected(android.widget.AdapterView<?> parent, View view, int pos, long id) {
                Prefs.setTargetPkg(MainActivity.this, pkgs.get(pos));
                Prefs.setTargetLabel(MainActivity.this, labels.get(pos));
            }
            @Override public void onNothingSelected(android.widget.AdapterView<?> parent) { }
        });
        box.addView(spinner);

        box.addView(header("2. Наложение поверх окон"));
        box.addView(note("Нужно, чтобы плавающая подсказка была видна поверх браузера."));
        Button ov = button("Разрешить наложение");
        ov.setOnClickListener(v -> {
            Intent i = new Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:" + getPackageName()));
            startActivity(i);
        });
        box.addView(ov);

        box.addView(header("3. Ключ MASS AI"));
        box.addView(note("Тот же токен, что у настольной версии. Хранится только на телефоне."));
        EditText token = new EditText(this);
        token.setHint("MASSAI_TOKEN");
        token.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
        token.setText(Prefs.token(this));
        token.setSingleLine(true);
        box.addView(token);

        CheckBox auto = new CheckBox(this);
        auto.setText("Авто: отмечать ответ и нажимать «Ответить»");
        auto.setChecked(Prefs.auto(this));
        auto.setOnCheckedChangeListener((v, c) -> Prefs.setAuto(MainActivity.this, c));
        box.addView(auto);

        Button save = button("Сохранить");
        save.setOnClickListener(v -> {
            Prefs.setToken(MainActivity.this, token.getText().toString().trim());
            Prefs.setAuto(MainActivity.this, auto.isChecked());
            refresh();
        });
        box.addView(save);

        box.addView(header("Ручной режим"));
        box.addView(note("Если подсказка не появилась: вставьте вопрос, а следующей строкой варианты (каждый с новой строки)."));
        final EditText manual = new EditText(this);
        manual.setHint("Вопрос\nвариант 1\nвариант 2");
        manual.setMinLines(3);
        manual.setGravity(Gravity.TOP | Gravity.START);
        manual.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_MULTI_LINE);
        box.addView(manual);
        final TextView manualOut = new TextView(this);
        manualOut.setTextSize(15);
        manualOut.setPadding(0, dp(8), 0, 0);
        box.addView(manualOut);
        Button ask = button("Узнать ответ");
        ask.setOnClickListener(v -> {
            manualOut.setText("спрашиваю…");
            String raw = manual.getText().toString();
            new Thread(() -> {
                String[] lines = raw.split("\n");
                String q = lines.length > 0 ? lines[0] : raw;
                java.util.List<String> opts = new java.util.ArrayList<>();
                for (int i = 1; i < lines.length; i++) if (!lines[i].trim().isEmpty()) opts.add(lines[i].trim());
                ScreenReader.Q sq = new ScreenReader.Q();
                sq.text = q.trim();
                sq.options = opts;
                Engine.Answer a = Engine.resolve(getApplicationContext(), sq);
                String out;
                if (a == null) out = "ИИ не ответил";
                else if (opts.isEmpty()) out = a.text + "  [" + a.source + ", " + Math.round(a.conf * 100) + "%]";
                else {
                    StringBuilder sb2 = new StringBuilder();
                    for (int i : a.idx) sb2.append(i + 1).append(". ").append(opts.get(i)).append("\n");
                    out = sb2 + "[" + a.source + ", " + Math.round(a.conf * 100) + "%]";
                }
                final String res = out;
                runOnUiThread(() -> manualOut.setText(res));
            }).start();
        });
        box.addView(ask);

        box.addView(header("Последний разбор экрана"));
        final TextView diag = new TextView(this);
        diag.setTextSize(11);
        diag.setTextColor(Color.parseColor("#777777"));
        box.addView(diag);
        Button showDiag = button("Обновить разбор");
        showDiag.setOnClickListener(v -> diag.setText(Prefs.getDiag(MainActivity.this).isEmpty()
                ? "пока пусто — откройте вопрос в приложении ЛМС" : Prefs.getDiag(MainActivity.this)));
        box.addView(showDiag);

        status = new TextView(this);
        status.setTextSize(12);
        status.setPadding(0, dp(18), 0, 0);
        box.addView(status);

        scroll.addView(box);
        setContentView(scroll);
    }

    @Override protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        String text = intent != null && intent.getStringExtra(Intent.EXTRA_TEXT) != null
                ? intent.getStringExtra(Intent.EXTRA_TEXT) : "";
        if (!text.isEmpty()) {
            android.content.ClipboardManager cm = (android.content.ClipboardManager) getSystemService(Context.CLIPBOARD_SERVICE);
            if (cm != null) cm.setPrimaryClip(android.content.ClipData.newPlainText("question", text));
            android.widget.Toast.makeText(this, "Текст скопирован — вставьте в поле «Ручной режим»", android.widget.Toast.LENGTH_LONG).show();
        }
    }

    @Override protected void onResume() {
        super.onResume();
        refresh();
    }

    private void refresh() {
        if (status == null) return;
        boolean acc = isAccessibilityOn();
        boolean ov = Settings.canDrawOverlays(this);
        String tok = Prefs.token(this).isEmpty() ? "не задан" : "сохранён";
        status.setText("Доступ к экрану: " + (acc ? "включён" : "выключен")
                + "\nНаложение: " + (ov ? "разрешено" : "запрещено")
                + "\nПриложение: " + (Prefs.targetPkg(this).isEmpty() ? "все" : Prefs.targetLabel(this))
                + "\nКлюч MASS AI: " + tok
                + "\nВопросов в базе: " + Prefs.count(this)
                + (Prefs.getLast(this).isEmpty() ? "" : "\nПоследний ответ: " + Prefs.getLast(this)));
    }

    private boolean isAccessibilityOn() {
        String me = getPackageName() + "/" + AssistService.class.getName();
        String enabled = Settings.Secure.getString(getContentResolver(), Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES);
        return enabled != null && enabled.contains(me);
    }

    private TextView header(String s) {
        TextView t = new TextView(this);
        t.setText(s);
        t.setTextSize(16);
        t.setTypeface(null, android.graphics.Typeface.BOLD);
        t.setPadding(0, dp(18), 0, dp(4));
        return t;
    }

    private TextView note(String s) {
        TextView t = new TextView(this);
        t.setText(s);
        t.setTextSize(12);
        t.setTextColor(Color.parseColor("#666666"));
        t.setPadding(0, 0, 0, dp(8));
        return t;
    }

    private Button button(String s) {
        Button b = new Button(this);
        b.setText(s);
        b.setAllCaps(false);
        return b;
    }

    private int dp(int v) {
        return (int) (v * getResources().getDisplayMetrics().density);
    }
}
