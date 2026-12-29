# Разработка и поддержка плагина

## Необходимые навыки

### 1. Lua для YaJarvis

- Плагин написан на Lua API 1.
- Важно помнить: `os.*` недоступен.
- Время форматируется вручную через `iso_from_unix`.
- `jarvis.fetch` возвращает `ok`, `status`, `body`.
- `jarvis.audio.state()` возвращает `active`, `playing`, `buffering`, `ended`, `pos`, `dur`, `error`.
- `jarvis.timers.every(ms, callback)` создаёт периодический таймер.

### 2. Subsonic API Navidrome

- Все запросы должны содержать `f=json`.
- Основные методы: `search3`, `getRandomSongs`, `getStarred2`, `getPlaylists`, `getPlaylist`, `getSong`, `stream`.
- Stream URL формируется через `subsonic_url`.

### 3. HomeMusic Hub API

- Базовый адрес: `http://192.168.0.165:8080`.
- Авторизация через cookie `hm_session`.
- Важные эндпоинты: `/api/wave/start`, `/api/wave/{session}/next`, `/api/star`, `/api/starred`, `/api/dislikes`, `/api/mixes/today`.

### 4. Сборка и деплой

- Синтаксис: `luac -p main.lua`.
- Сборка zip: `zip -q -r homemusic-navidrome.zip plugin.json main.lua`.
- Загрузка: `POST /api/plugins/upload`.
- Перезапуск: `ssh root@192.168.0.43:2222 'sh /data/opt/jarvisd/jarvisd.sh restart'`.

### 5. Диагностика

- Лог Ярвиса: `/tmp/jarvisd/jarvisd.log` на станции.
- `/api/music` показывает текущее состояние плагина.
- `S.last_error` показывает последнюю ошибку волны/Hub.
- LAN-приёмник: `journalctl --user -u homemusic-lan-receiver.service`.

### 6. LAN-приёмник HomeMusic

- Сервис на ПК: `homemusic-lan-receiver.service`.
- Файлы: `/var/home/admin/.local/bin/homemusic-lan-receiver.py`, `/var/home/admin/.local/bin/homemusic-lan-tls-gate`.
- Конфиг: `/var/home/admin/.config/homemusic-lan-receiver/config.json`.
- mDNS: Avahi публикует `_tempus-lan._tcp` на порту 47820.
- TLS gate слушает `0.0.0.0:47820` и перенаправляет в backend `127.0.0.1:47821`.

### 7. Работа с версиями

- Версия хранится в `plugin.json`.
- При каждом изменении `main.lua` нужно увеличивать версию в `plugin.json`.
- После загрузки плагина обычно нужен рестарт `jarvisd`.

### 8. Тестирование

- Проверка синтаксиса: `luac -p main.lua`.
- Проверка `/api/music`: `curl -s -b /tmp/opencode/jarvis_home.cookies -H 'X-Jarvis: 1' http://192.168.0.43:8080/api/music`.
- Проверка логов: `ssh ... 'tail -n 50 /tmp/jarvisd/jarvisd.log'`.
- Проверка LAN-приёмника: `journalctl --user -u homemusic-lan-receiver.service -n 50`.

### 9. Частые ошибки

| Ошибка | Причина | Решение |
|---|---|---|
| Некорректный JSON | Navidrome вернул XML (нет `f=json`) | Добавить `f=json` в URL |
| HTTP 422 от Hub | Неверный формат события (например `ts` не ISO) | Проверить поля PlayEventIn |
| Таймаут Lua-таймера | Сетевой вызов в `watch_tick` слишком долгий | Уменьшить timeout Hub |
| `attempt to call a nil value` | Функция объявлена как `local` после вызова | Сделать функцию глобальной или перенести объявление |
| `os is nil` | `os.*` недоступен в Lua Ярвиса | Форматировать время вручную |
| Молчание после 3 треков | `wave_next_batch` вернул ошибку или нет library-треков | Проверить `S.last_error` и логи |

### 10. Правила изменения кода

- Всегда увеличивать версию в `plugin.json`.
- Всегда проверять синтаксис через `luac`.
- Всегда собирать zip и загружать через `/api/plugins/upload`.
- После загрузки перезапускать `jarvisd`.
- Не использовать `os.*`.
- Не делать долгих сетевых вызовов в `watch_tick`.
- Не ломать `handle_music` для существующих op.
- Сохранять `network_allow` в plugin.json как `192.168.0.0/16`.