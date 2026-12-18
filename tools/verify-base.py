#!/usr/bin/env python3
"""Сверка базы ответов Synergy Assist бесплатными моделями TokenRouter.

Вопрос проверяют две модели; при расхождении — третья. Ответ меняем только при согласии
большинства и отличии от текущего.
"""
import json, os, re, sqlite3, sys, time, urllib.request, shutil, datetime
from concurrent.futures import ThreadPoolExecutor

DB = os.path.expanduser('~/Library/Application Support/SynergyAssist/questions.db')
KEY = os.environ.get('TOKENROUTER_API_KEY', '')
API = 'https://api.tokenrouter.com/v1/chat/completions'
MODELS = ['deepseek/deepseek-v4.1-flash-1017-free', 'z-ai/glm-5.3-flash-free',
          'deepseek/deepseek-v4.1-flash-1214-free']
LOG = os.path.expanduser('~/Documents/synergy-assist-сверка.log')
REPORT = os.path.expanduser('~/Documents/synergy-assist-сверка.json')


def norm(s):
    s = (s or '').lower()
    s = re.sub(r'[^a-zа-яё0-9]+', ' ', s)
    return re.sub(r'\s+', ' ', s).strip()


def ask(model, text, options, multi):
    if not options:
        rule = 'Текстовый ответ: верни слово или короткую фразу. JSON {"answer":"<текст>","confidence":0..1}'
    elif multi:
        rule = 'Верни все верные варианты. JSON {"answers":[<номера>],"confidence":0..1}'
    else:
        rule = 'Выбери один верный вариант. JSON {"answer":<номер>,"confidence":0..1}'
    body = {'model': model, 'max_tokens': 6000, 'temperature': 0,
            'messages': [{'role': 'system', 'content': 'Ты эксперт по социальной работе, дефектологии и законам РФ. '
                                                       'Отвечай сразу, без рассуждений. ' + rule + ' Только JSON.'},
                         {'role': 'user', 'content': 'Вопрос: ' + text +
                          (('\nВарианты:\n' + '\n'.join(f'{i+1}) {o}' for i, o in enumerate(options))) if options else '')}]}
    req = urllib.request.Request(API, data=json.dumps(body).encode(),
                                 headers={'Authorization': 'Bearer ' + KEY, 'Content-Type': 'application/json'})
    for attempt in range(3):
        try:
            with urllib.request.urlopen(req, timeout=90) as r:
                d = json.load(r)
            msg = d['choices'][0]['message']
            out = (msg.get('content') or '') + '\n' + (msg.get('reasoning_content') or '')
            obj = json.loads(re.search(r'\{.*\}', out, re.S).group(0))
            if not options:
                return str(obj.get('answer', '')).strip() or None
            nums = obj.get('answers') if multi else [obj.get('answer')]
            nums = nums or []
            idx = sorted({int(n) - 1 for n in nums if str(n).strip().lstrip('-').isdigit() and 1 <= int(n) <= len(options)})
            return idx or None
        except Exception:
            time.sleep(2 + attempt * 3)
    return None


def same(a, b):
    return a == b


def work(row):
    rid, text, opts_raw, old = row
    try:
        options = json.loads(opts_raw) if opts_raw else []
    except Exception:
        options = []
    multi = bool(old) and '\n' in old
    v1 = ask(MODELS[0], text, options, multi)
    v2 = ask(MODELS[1], text, options, multi)
    votes = [v for v in (v1, v2) if v is not None]
    if v1 is not None and v2 is not None and not same(v1, v2):
        v3 = ask(MODELS[2], text, options, multi)
        if v3 is not None:
            votes.append(v3)
    if not votes:
        return {'id': rid, 'text': text, 'status': 'нет ответа'}
    best = max({tuple(v) if isinstance(v, list) else v: sum(1 for x in votes if same(x, v)) for v in votes}.items(),
               key=lambda kv: kv[1])
    val, cnt = best
    val = list(val) if isinstance(val, tuple) else val
    agree = cnt * 2 > len(votes)          # строгое большинство
    if not agree:
        return {'id': rid, 'text': text, 'status': f'спор {cnt}/{len(votes)}'}
    if isinstance(val, list):
        new = '\n'.join(options[i] for i in val)
        old_idx = [i for i, o in enumerate(options) if norm(o) in {norm(p) for p in (old or '').split('\n')}]
        changed = old_idx != val
    else:
        new = val
        changed = norm(old) != norm(val)
    return {'id': rid, 'text': text, 'status': 'ok' if changed else 'совпало',
            'old': old, 'new': new, 'agree': f'{cnt}/{len(votes)}'}


def main():
    if not KEY:
        print('нет TOKENROUTER_API_KEY'); return 1
    limit = int(sys.argv[1]) if len(sys.argv) > 1 else 0
    shutil.copy(DB, DB + '.bak-' + datetime.datetime.now().strftime('%Y%m%d-%H%M%S'))
    con = sqlite3.connect(DB)
    rows = con.execute("SELECT rowid, text, opts, answer FROM q WHERE source != 'сверка моделей' AND length(text) > 14 ORDER BY updated DESC").fetchall()
    if limit:
        rows = rows[:limit]
    print(f'проверяем: {len(rows)}', flush=True)
    results, done = [], 0
    with open(LOG, 'w', encoding='utf-8') as log, ThreadPoolExecutor(max_workers=8) as pool:
        for res in pool.map(work, rows):
            done += 1
            results.append(res)
            log.write(f"[{done}] {res['status']} | {res['text'][:60]}\n")
            if res.get('status') == 'ok':
                log.write(f"    {res['old'][:60]!r} -> {res['new'][:60]!r} ({res['agree']})\n")
            log.flush()
    changed = [r for r in results if r['status'] == 'ok']
    for r in changed:
        con.execute('UPDATE q SET answer=?, confidence=0.95, source=? WHERE rowid=?',
                    (r['new'], 'сверка моделей', r['id']))
    con.commit()
    summary = {'проверено': len(results), 'изменено': len(changed),
               'совпало': sum(1 for r in results if r['status'] == 'совпало'),
               'споры': sum(1 for r in results if r['status'].startswith('спор')),
               'без ответа': sum(1 for r in results if r['status'] == 'нет ответа'),
               'changes': changed}
    json.dump(summary, open(REPORT, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(f"изменено {len(changed)}, совпало {summary['совпало']}, споров {summary['споры']}, без ответа {summary['без ответа']}")
    return 0


if __name__ == '__main__':
    sys.exit(main())
