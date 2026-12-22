"""Exercise an already running local server with deterministic mock tools."""
import json
import os
import time
from urllib.request import Request, urlopen

URL = 'http://127.0.0.1:%d/v1/chat/completions' % int(os.getenv('PORT', '18653'))
DATA = {
    'lookup_order': {'A123': {'tracking_id': 'ZX802'}},
    'track': {'ZX802': '大阪南営業所'},
    'stock': {'R19': 17, 'K28': 6},
}
TOOLS = [
    {'type': 'function', 'function': {
        'name': name, 'description': description,
        'parameters': {'type': 'object', 'properties': {
            'id': {'type': 'string', 'description': label}}, 'required': ['id']}}}
    for name, description, label in [
        ('lookup_order', '注文の追跡番号を取得', '注文番号'),
        ('track', '荷物の現在地を取得', '追跡番号'),
        ('stock', '商品の在庫数を取得', '商品コード')]
]
CASES = [
    ('商品R19の在庫を調べ、数字だけ答えて。', '17', [('stock', 'R19')]),
    ('注文A123の荷物の現在地を調べて、場所の名前だけ答えて。', '大阪南営業所',
     [('lookup_order', 'A123'), ('track', 'ZX802')]),
    ('商品R19とK28の在庫を調べ、合計を数字だけで答えて。', '23',
     [('stock', 'R19'), ('stock', 'K28')]),
]


def chat(messages, tools, limit):
    data = dict(model='muse-glimmer-1.5-30b', temperature=0, reasoning_effort='low',
                max_tokens=limit, messages=messages, tools=tools, tool_choice='auto')
    req = Request(URL, json.dumps(data).encode(), {'Content-Type': 'application/json'})
    with urlopen(req, timeout=150) as response:
        return json.load(response)


def run(question, expected, required):
    messages = [dict(role='user', content=question)]
    calls, cached = [], []
    start = time.monotonic()
    for _ in range(5):
        reply = chat(messages, TOOLS, 512)
        cached.append(reply['timings']['cache_n'])
        message = reply['choices'][0]['message']
        message.pop('reasoning_content', None)
        messages.append(message)
        if not message.get('tool_calls'):
            break
        for call in message['tool_calls']:
            fn = call['function']
            name = fn['name']
            key = json.loads(fn['arguments'])['id']
            calls.append((name, key))
            result = DATA[name][key]
            messages.append(dict(role='tool', tool_call_id=call['id'],
                                 content=json.dumps(result, ensure_ascii=False)))
    ok = (not message.get('tool_calls') and (message.get('content') or '').strip() == expected
          and (sorted(calls) == sorted(required) if all(name == 'stock' for name, _ in required) else calls == required))
    return dict(ok=ok, seconds=round(time.monotonic()-start, 3), cached=cached, calls=calls)


if __name__ == '__main__':
    chat([dict(role='user', content='Say hello.')], [], 64)
    results = [run(*case) for case in CASES]
    print(json.dumps(results, ensure_ascii=False, indent=2))
    print('Total %.3f s' % sum(r['seconds'] for r in results))
    if not all(r['ok'] for r in results):
        raise SystemExit('Unexpected answer or tool call sequence')
