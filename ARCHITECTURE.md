# Архитектура плагина HomeMusic Navidrome

## Общая схема

```
Яндекс Станция Миди
  └── YaJarvis 0.11.8
        └── Lua-плагин homemusic-navidrome
              ├── jarvis.audio (MP3 stream player)
              ├── jarvis.fetch (HTTP к Navidrome/Hub)
              ├── jarvis.timers (автопереход)
              └── snapshot -> /api/music -> веб-панель и LAN-приёмник

ПК 192.168.0.165
  ├── Navidrome :4533 (музыка, Subsonic API)
  ├── HomeMusic Hub :8080 (волна, микс, лайки/дизлайки)
  └── homemusic-lan-receiver :47820 (TLS-мост для HomeMusic "Пульт")
```

## Основные сущности в main.lua

### Глобальное состояние `S`

| Поле | Назначение |
|---|---|
| `current` | текущий трек |
| `url` | URL текущего потока |
| `playing` | играет ли сейчас |
| `paused` | на паузе ли |
| `pos` | позиция в секундах |
| `duration` | длительность текущего трека |
| `queue` | очередь треков |
| `index` | текущий индекс в очереди (1-based) |
| `last_error` | последняя ошибка |
| `wave_session` | ID сессии «Моей волны» |
| `wave_title` | название волны |
| `wave_played` | события played для Hub |
| `wave_queued` | refs треков, которые ещё впереди |
| `wave_prefetching` | флаг prefetch |
| `wave_prefetched` | уже добавленные префетчем треки |
| `wave_event_counter` | счётчик event_id |
| `no_repeat` | не зацикливать одиночный трек |
| `skip_requested` | запрос пропуска (для LAN-приёмника) |
| `liked_ids` | кэш лайков |
| `liked_at` | время обновления кэша лайков |
| `watch_timer` | таймер автоперехода |
| `advancing` | защита от реентерантности |

### Основные функции

| Функция | Назначение |
|---|---|
| `cfg()` | настройки плагина |
| `subsonic_url(path, params)` | URL Subsonic API |
| `hub_headers(extra)` | заголовки для Hub, включая cookie |
| `fetch_json(url, opts)` | HTTP-запрос через `jarvis.fetch` |
| `subsonic_json(path, params)` | Subsonic JSON с проверкой status |
| `hub_json(method, path, body, timeout_ms)` | Hub JSON |
| `make_track(s)` | нормализация трека для UI/очереди |
| `hub_track_to_song(t)` | конвертация Hub track в song |
| `remote_state()` | состояние для панели/ядра |
| `play_song(song, start_sec)` | запуск трека через `jarvis.audio.play` |
| `queue_songs(songs, start_index)` | установка очереди |
| `advance_queue()` | переход к следующему треку |
| `watch_tick()` | таймер: проверка окончания трека и prefetch |
| `play_wave()` | запуск «Моей волны» |
| `play_mix_day()` | запуск «Микса дня» |
| `wave_next_batch()` | запрос следующего батча волны |
| `wave_prefetch()` | предзагрузка следующего батча |
| `wave_append_event(kind)` | запись played/skip/start события |
| `get_liked_ids(force, timeout_ms)` | получение лайков из Hub |
| `set_liked(id, title, artist, liked)` | лайк/анлайк |
| `set_disliked(id, title, artist)` | дизлайк |
| `handle_music(req)` | обработка op от Ярвиса и LAN |

### Обработчики `handle_music`

| op | Действие |
|---|---|
| `play` | поиск и воспроизведение по запросу |
| `play_liked` | воспроизведение понравившихся |
| `play_playlist` | воспроизведение плейлиста |
| `play_id` | воспроизведение по ID Navidrome |
| `state` | текущее состояние |
| `snapshot` | snapshot для панели/LAN |
| `pause` | пауза |
| `resume` | продолжение |
| `stop` | остановка |
| `next` / `prev` | переключение трека |
| `enqueue` | добавление найденных треков в очередь |
| `search` | поиск треков |
| `library` | разделы и плейлисты |
| `playlist_items` | треки плейлиста/волны/микса |
| `like` | лайк/анлайк |
| `dislike` | дизлайк + автопропуск |
| `repeat` | заглушка |
| `volume` | заглушка |
| `related` | текущий трек |
| `seek` | перемотка |
| `queue_play` | запуск трека из очереди по индексу |

### Взаимодействие с Hub

Используемые эндпоинты:

- `POST /api/wave/start` — старт волны.
- `POST /api/wave/{session}/next` — следующий батч.
- `GET /api/starred` — лайки.
- `POST /api/star` — лайк/анлайк.
- `POST /api/dislikes` — дизлайк.
- `DELETE /api/dislikes` — снятие дизлайка.
- `GET /api/mixes/today` — микс дня.
- `GET /rest/getPlaylist.view` — треки плейлиста.

### Взаимодействие с Navidrome

Subsonic API:

- `/rest/search3.view`
- `/rest/getRandomSongs.view`
- `/rest/getStarred2.view`
- `/rest/getPlaylists.view`
- `/rest/getPlaylist.view`
- `/rest/getSong.view`
- `/rest/stream.view`

Обязательно `f=json`, иначе Navidrome вернёт XML и плагин упадёт с «Некорректный JSON».

### LAN-приёмник HomeMusic

Плагин отдаёт snapshot с полями:

- `source = homemusic-navidrome`
- `playing`, `paused`, `active`
- `track`
- `pos`, `dur`
- `status`
- `history`, `next`, `prev`
- `can_reorder`
- `can_like`
- `liked_ids`
- `queue`, `queue_index`

Внешний receiver на ПК (`homemusic-lan-receiver.py`) использует этот snapshot и команды `play`, `pause`, `next`, `previous`, `seek`, `volume`, `device_volume`, `queue_state`, `edit`.

## Поток данных при «Моей волне»

1. `play_wave()` вызывает `POST /api/wave/start`.
2. Hub возвращает 5 треков.
3. Плагин фильтрует playable library-треки (`is_playable_track`).
4. `queue_songs(songs, 1)` устанавливает очередь.
5. `play_song(songs[1], 0)` запускает первый трек.
6. `watch_tick()` каждую секунду проверяет `jarvis.audio.state()`.
7. При `ended`, `stopped`, `failed` или `near_end` вызывается `advance_queue()`.
8. Если очередь почти закончилась, вызывается `wave_prefetch()`.
9. При конце очереди вызывается `wave_next_batch()`, который запрашивает следующие треки.
10. При успешном ответе очередь заменяется, индекс сбрасывается в 1, воспроизводится следующий трек.
11. При ошибке Hub трек останавливается, ошибка сохраняется в `S.last_error`.

## Важные инварианты

- `S.index` всегда 1-based.
- `advance_queue()` защищён флагом `S.advancing`.
- `wave_prefetch()` защищён флагом `S.wave_prefetching`.
- `play_song()` всегда очищает `S.last_error` при успехе.
- `S.wave_session` не сбрасывается при переходе между треками волны.
- `no_repeat = true` только для треков, запущенных через `play_id` (LAN-очередь телефона).

## Известные ограничения

- Hub stream (`/api/listen/stream?ref=...`) не воспроизводится без cookie, поэтому catalog-only треки пропускаются.
- `repeat`, `shuffle`, `speed`, `timer` в snapshot возвращаются как заглушки.
- `history`, `next`, `prev` в snapshot пусты.
- `os.*` недоступен в Lua-среде Ярвиса; время форматируется вручную.
- `jarvis.audio.play` не поддерживает произвольные HTTP-заголовки.
## Радио Navidrome

- Источник: `getInternetRadioStations.view`.
- Станции кэшируются на 60 секунд в `S.radio_stations`.
- В `library` добавляется секция `radio` с количеством станций.
- `playlist_items(id="radio")` возвращает псевдотреки с ID `radio:<id>`.
- `play_id` и `play_playlist` распознают радио и запускают станцию.
- Состояние живого потока: `S.live`, `S.live_station_id`, `S.live_station_name`, `S.live_station_url`.
- `watch_tick()` в режиме `live` только обновляет позицию/ошибку и не запускает автопереход.
- `pause` останавливает поток, но сохраняет режим; `resume` переподключается к эфиру.
- `stop` сбрасывает режим радио.
- `next`/`prev` переключают станцию в списке.
- `seek`, `queue_play`, `enqueue`, `like`, `dislike` для радио возвращают понятные ошибки.

Известные ограничения радио:

- Потоковые хосты и их редиректы должны быть разрешены в `network_allow`.
- Ядро Ярвиса может не воспроизводить HLS/AAC/OGG-потоки, если станция отдаёт не MP3/ICY.
