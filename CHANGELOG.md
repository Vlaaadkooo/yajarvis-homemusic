## 1.2.27
- Исправлены local/global функции: maze, play_song, queue_songs сделаны доступными для play_album_query/play_artist_query.
- Добавлены album/artist поиск и воспроизведение.
- Добавлены music_words для альбом/исполнитель/артист/группа/музыка.

## 1.2.22
- Улучшена диагностика HTTP-ошибок Hub: fetch_json теперь показывает сырой ответ/деталь.

# Changelog

## 1.2.21
- Исправлено формирование `ts` для событий HomeMusic Hub: `os.*` недоступен в Lua Ярвиса, время теперь форматируется вручную через `iso_from_unix`.

## 1.2.20
- `wave_append_event` отправляет ISO-дату вместо миллисекунд, устраняя HTTP 422 от Hub.

## 1.2.19
- Функция `wave_append_event` сделана глобальной, чтобы вызовы из `play_wave`/`advance_queue` находили её.

## 1.2.18
- Исправлен таймаут Lua-таймера: `wave_next_batch` использует короткий timeout Hub.
- `watch_tick` сначала проверяет аудио-состояние, затем делает prefetch в `pcall`.

## 1.2.17
- Исправлено определение `nd_id` в `play_song` для обычных Navidrome-треков.
- Добавлены lowercase-поля `title`, `artist`, `author`, `album`, `duration` в `make_track`.
- Добавлен fallback на список `artists` для HomeMusic Hub.

## 1.2.16
- Добавлена поддержка треков без `nd_song_id` (попытка Hub stream, фильтрация playable).
- Добавлен `ref` в `make_track` и `hub_track_to_song`.

## 1.2.15
- Исправлено определение `nd_id` в `play_song`.

## 1.2.14
- Добавлена проверка состояния лайка: «уже в понравившихся», «не в понравившихся».

## 1.2.13
- `wave_prefetching` сбрасывается на успехе и ошибке.
- `wave_next_batch` не делает лишние `/next` при успешном ответе без library-треков.
- Добавлены `start`-события для волновых треков.

## 1.2.12
- Финальное ревью, исправления prefetch и next-вызовов.

## 1.2.11
- Добавлен `last_error` в snapshot и remote_state.
- Усилен автопереход: `near_end` detection.
- `wave_next_batch` повторяет попытки до 5 раз.

## 1.2.10
- Добавлен `near_end` в `watch_tick`.

## 1.2.9
- `advance_queue` повторяет попытки воспроизведения при ошибках.

## 1.2.8
- `wave_next_batch` делает до 5 попыток.

## 1.2.7
- Дизлайк с автопропуском трека.
- Добавлен `skip_requested` для LAN-приёмника.

## 1.2.6
- Добавлен `skip_requested` в snapshot.

## 1.2.5
- Добавлен `no_repeat` для треков из LAN-очереди.
- `play_id` устанавливает `no_repeat = true`.

## 1.2.4
- Добавлены `play_id`, `seek`, `queue_play`.
- Добавлены `queue`, `queue_index` в snapshot.

## 1.2.3
- Исправлено отображение времени/длительности в веб-панели.

## 1.2.2
- Базовая версия с лайками, дизлайками, автопереходом.