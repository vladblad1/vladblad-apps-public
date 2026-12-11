"""Проверка: адреса ElevenLabs копятся, а не заменяются последним ответом DNS (20.11.2026)."""
import importlib.util, os, tempfile

spec = importlib.util.spec_from_file_location("bl", os.path.join(os.path.dirname(__file__), "boot-lock.py"))
bl = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bl)

day = 86400
seen = bl.eleven_merge({}, ["34.8.184.191", "34.36.213.91"], 0)
seen = bl.eleven_merge(seen, ["34.107.224.35"], day)
assert set(seen) == {"34.8.184.191", "34.36.213.91", "34.107.224.35"}, seen
seen = bl.eleven_merge(seen, [], 2 * day)  # пустой ответ DNS ничего не стирает
assert len(seen) == 3
seen = bl.eleven_merge(seen, ["34.107.224.35"], 31 * day)  # месяц без ответа — адрес уходит
assert set(seen) == {"34.107.224.35"}, seen

with tempfile.TemporaryDirectory() as d:
    bl.ELEVEN_SEEN = d + "/seen.json"
    assert bl.eleven_seen_load() == {}
    bl.eleven_seen_save({"1.2.3.4": 5.0})
    assert bl.eleven_seen_load() == {"1.2.3.4": 5.0}
    open(bl.ELEVEN_SEEN, "w").write("мусор")
    assert bl.eleven_seen_load() == {}
print("ok")
