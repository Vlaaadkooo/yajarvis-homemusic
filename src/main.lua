local S = {
  current = nil,
  url = nil,
  playing = false,
  paused = false,
  pos = 0,
  queue = {},
  index = 0,
  last_error = "",
  wave_session = nil,
  wave_title = nil,
  wave_played = {},
  wave_queued = {},
  wave_prefetching = false,
  wave_prefetched = {},
  wave_event_counter = 0,
  last_playlist_id = nil,
  last_playlist_name = nil,
  last_liked = false,
  last_mix = false,
  liked_ids = nil,
  liked_at = 0,
  watch_timer = nil,
  advancing = false,
  duration = 0,
  no_repeat = false,
  skip_requested = false,
  live = false,
  live_station_id = nil,
  live_station_name = nil,
  live_station_url = nil,
  radio_stations = nil,
  radio_at = 0,
}

local function cfg()
  local s = jarvis.settings or {}
  return {
    base = tostring(s.base_url or "http://192.168.0.165:4533"),
    user = tostring(s.username or "admin"),
    pass = tostring(s.password or ""),
    hub = tostring(s.hub_url or "http://192.168.0.165:8080"),
    cookie = tostring(s.hub_cookie or ""),
  }
end

local function subsonic_url(path, params)
  local c = cfg()
  local q = "u=" .. jarvis.urlencode(c.user)
      .. "&p=" .. jarvis.urlencode(c.pass)
      .. "&v=1.16.1&c=yajarvis&f=json"
  if params and params ~= "" then q = q .. "&" .. params end
  return c.base .. path .. "?" .. q
end

local cover_cache = {}
local COVER_CACHE_MAX = 64

local function cover_mime(b64)
  local head = tostring(b64 or ""):sub(1, 8)
  if head:sub(1, 4) == "/9j/" then return "image/jpeg" end
  if head:sub(1, 4) == "iVBO" then return "image/png" end
  if head:sub(1, 4) == "UklG" then return "image/webp" end
  if head:sub(1, 4) == "R0lG" then return "image/gif" end
  return "image/jpeg"
end

local function cover_data_uri(url)
  if type(url) ~= "string" or url == "" then return "" end
  if url:match("^data:") then return url end
  local hit = cover_cache[url]
  if hit then return hit end
  if not url:match("^https?://") then return url end
  local ok, res = pcall(jarvis.fetch, url, {
    method = "GET",
    timeout_ms = 4000,
    headers = { ["Accept"] = "image/webp,image/png,image/jpeg,image/*;q=0.8" },
    response_encoding = "base64",
  })
  if not ok or type(res) ~= "table" or not res.ok then return url end
  local b64 = tostring(res.body_base64 or "")
  if #b64 == 0 or #b64 > 1400000 then return url end
  local uri = "data:" .. cover_mime(b64) .. ";base64," .. b64
  local keys = {}
  for k in pairs(cover_cache) do keys[#keys + 1] = k end
  if #keys >= COVER_CACHE_MAX then
    for i = 1, #keys - COVER_CACHE_MAX + 1 do cover_cache[keys[i]] = nil end
  end
  cover_cache[url] = uri
  return uri
end

local function cached_cover_url(url)
  if type(url) ~= "string" or url == "" then return nil end
  if url:match("^data:") then return url end
  return cover_cache[url]
end

local function track_cover_url(track)
  if type(track) ~= "table" then return "" end
  return tostring(track.cover or track.Cover or track.Art or track.art or track.Thumb or track.thumb or "")
end

local function set_track_cover(track, uri)
  if type(track) ~= "table" or type(uri) ~= "string" or uri == "" then return track end
  track.cover = uri
  track.Cover = uri
  track.Art = uri
  track.art = uri
  track.Thumb = uri
  track.thumb = uri
  if track.coverArt ~= nil then track.coverArt = uri end
  return track
end

local function hydrate_track_cover(track, allow_fetch)
  if type(track) ~= "table" then return track end
  local url = track_cover_url(track)
  if url == "" or url:match("^data:") then return track end
  local uri = allow_fetch and cover_data_uri(url) or cached_cover_url(url)
  if uri and uri ~= "" and uri ~= url then set_track_cover(track, uri) end
  return track
end

local function hydrate_cover_list(tracks, max_fetch, budget_ms)
  local started = tonumber(jarvis.now()) or 0
  local fetched = 0
  for _, t in ipairs(tracks or {}) do
    local url = track_cover_url(t)
    if url ~= "" and not url:match("^data:") then
      local hit = cached_cover_url(url)
      if hit then
        set_track_cover(t, hit)
      elseif fetched < (max_fetch or 20)
          and ((tonumber(jarvis.now()) or 0) - started) < (budget_ms or 1500) then
        local uri = cover_data_uri(url)
        if uri ~= url then set_track_cover(t, uri) end
        fetched = fetched + 1
      end
    end
  end
end

local function hub_headers(extra)
  local c = cfg()
  local h = { ["Accept"] = "application/json" }
  if c.cookie ~= "" then
    h["Cookie"] = "hm_session=" .. c.cookie
  end
  if extra then
    for k, v in pairs(extra) do h[k] = v end
  end
  return h
end

local function fetch_json(url, opts)
  opts = opts or {}
  opts.timeout_ms = opts.timeout_ms or 15000
  local ok, res = pcall(jarvis.fetch, url, opts)
  if not ok then return nil, "Ошибка сети: " .. tostring(res) end
  if not res or not res.ok then
    local body = tostring(res and res.body or "")
    local detail = body:match('"detail"%s*:%s*"([^"]*)"')
    if not detail then
      detail = body:match('"msg"%s*:%s*"([^"]*)"')
    end
    if not detail or detail == "" then
      detail = body:gsub("%s+", " "):sub(1, 240)
    end
    if detail and detail ~= "" then
      return nil, "Сервис: " .. detail
    end
    return nil, "Сервис вернул HTTP " .. tostring(res and res.status or "?")
  end
  local ok2, data = pcall(jarvis.json.decode, res.body)
  if not ok2 or type(data) ~= "table" then
    return nil, "Некорректный JSON в ответе"
  end
  return data, nil
end

local function subsonic_json(path, params)
  local url = subsonic_url(path, params)
  local data, err = fetch_json(url)
  if err then return nil, err end
  local sr = data["subsonic-response"]
  if type(sr) ~= "table" or sr.status ~= "ok" then
    local msg = type(sr) == "table" and tostring(sr.error and sr.error.message or sr.status) or "ошибка"
    return nil, "Navidrome: " .. msg
  end
  return sr, nil
end

local function hub_json(method, path, body, timeout_ms)
  local c = cfg()
  if c.cookie == "" then
    return nil, "Не задан ключ сессии HomeMusic (hub_cookie) в настройках плагина."
  end
  local url = c.hub:gsub("/+$", "") .. path
  local opts = {
    method = method or "GET",
    headers = hub_headers(body and { ["Content-Type"] = "application/json" } or nil),
    timeout_ms = timeout_ms or 20000,
  }
  if body then
    opts.body = jarvis.json.encode(body)
  end
  local data, err = fetch_json(url, opts)
  if err then
    if tostring(err):find("HTTP 401") then
      return nil, "Сессия HomeMusic истекла. Обновите ключ сессии в настройках плагина."
    end
    return nil, err
  end
  return data, nil
end

local function as_array(v)
  if type(v) ~= "table" then return {} end
  if v.id then return { v } end
  return v
end

local function search_tracks(query, count)
  count = count or 10
  local sr, err = subsonic_json("/rest/search3.view",
    "query=" .. jarvis.urlencode(query or "") .. "&songCount=" .. tostring(count) .. "&artistCount=3&albumCount=3&albumSongCount=3")
  if err then return nil, err end
  local sr3 = sr.searchResult3 or {}
  return as_array(sr3.song), nil
end

local function search_hub_tracks(query, count)
  count = count or 10
  local data, err = hub_json("GET", "/api/search?q=" .. jarvis.urlencode(query or ""), nil, 5000)
  if err or type(data) ~= "table" then return {}, err end
  local out = {}
  for _, t in ipairs(data.tracks or {}) do
    local s = hub_track_to_song(t)
    if s and is_playable_track(s) then
      out[#out+1] = s
      if #out >= count then break end
    end
  end
  return out, nil
end

local function search_albums(query, count)
  count = count or 10
  local sr, err = subsonic_json("/rest/search3.view",
    "query=" .. jarvis.urlencode(query or "") .. "&albumCount=" .. tostring(count) .. "&songCount=0&artistCount=0")
  if err then return nil, err end
  local sr3 = sr.searchResult3 or {}
  return as_array(sr3.album), nil
end

local function album_songs(id)
  local sr, err = subsonic_json("/rest/getAlbum.view", "id=" .. jarvis.urlencode(id))
  if err then return nil, err, nil, nil end
  local al = sr.album or {}
  local songs = as_array(al.song or al.entry)
  return songs, nil, tostring(al.name or ""), tostring(al.artist or "")
end

local function play_album_query(query)
  clear_live()
  local q = tostring(query or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if q == "" then return nil, "Какой альбом включить?" end
  local albums, err = search_albums(q, 10)
  if err then return nil, err end
  if not albums or #albums == 0 then
    -- попробовать только последнее слово как название альбома
    local last = q:match("(%S+)%s*$")
    if last and last ~= q then
      albums, err = search_albums(last, 10)
    end
  end
  if not albums or #albums == 0 then
    return nil, "Альбом «" .. q .. "» не найден."
  end
  -- выбрать лучший: точное совпадение названия, затем совпадение исполнителя
  local best = albums[1]
  local ql = maze(q)
  for _, a in ipairs(albums) do
    local name = maze(a.name or "")
    local artist = maze(a.artist or "")
    if name ~= "" and (ql == name or ql:find(name, 1, true)) then best = a; break end
    if artist ~= "" and ql:find(artist, 1, true) and best == albums[1] then best = a end
  end
  local songs, aerr, aname, aartist = album_songs(tostring(best.id or ""))
  if aerr then return nil, aerr end
  if not songs or #songs == 0 then
    return nil, "В альбоме «" .. tostring(best.name or q) .. "» нет треков."
  end
  S.last_liked, S.last_mix, S.wave_session = false, false, nil
  S.wave_prefetching = false
  S.wave_prefetched = {}
  S.last_playlist_id = tostring(best.id or "")
  S.last_playlist_name = tostring(best.name or aname or q)
  queue_songs(songs, 1)
  return play_song(songs[1], 0)
end

local function play_artist_query(query)
  clear_live()
  local q = tostring(query or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if q == "" then return nil, "Какого исполнителя включить?" end
  local songs, err = search_tracks(q, 15)
  if err then return nil, err end
  if not songs or #songs == 0 then
    return nil, "Треки исполнителя «" .. q .. "» не найдены."
  end
  S.last_liked, S.last_mix, S.wave_session = false, false, nil
  S.wave_prefetching = false
  S.wave_prefetched = {}
  queue_songs(songs, 1)
  return play_song(songs[1], 0)
end

local function random_songs(count)
  count = count or 10
  local sr, err = subsonic_json("/rest/getRandomSongs.view", "size=" .. tostring(count))
  if err then return nil, err end
  return as_array((sr.randomSongs or {}).song), nil
end

local function starred_songs()
  local sr, err = subsonic_json("/rest/getStarred2.view", "")
  if err then return nil, err end
  local s2 = sr.starred2 or {}
  return as_array(s2.song), nil
end

local function list_playlists()
  local sr, err = subsonic_json("/rest/getPlaylists.view", "")
  if err then return nil, err end
  local pls = sr.playlists and as_array(sr.playlists.playlist) or {}
  return pls, nil
end

local function playlist_songs(id)
  local sr, err = subsonic_json("/rest/getPlaylist.view", "id=" .. jarvis.urlencode(id))
  if err then return nil, err end
  local pl = sr.playlist or {}
  return as_array(pl.entry), pl.name
end

local function stream_url(id)
  return subsonic_url("/rest/stream.view", "id=" .. jarvis.urlencode(id))
end

local function clear_live()
  S.live = false
  S.live_station_id = nil
  S.live_station_name = nil
  S.live_station_url = nil
end

local function radio_stations(force)
  local now = tonumber(jarvis.now()) or 0
  if not force and type(S.radio_stations) == "table"
      and (now - (tonumber(S.radio_at) or 0)) < 60000 then
    return S.radio_stations
  end
  local sr, err = subsonic_json("/rest/getInternetRadioStations.view", "")
  if err then return nil, err end
  local container = type(sr.internetRadioStations) == "table" and sr.internetRadioStations or {}
  local list = as_array(container.internetRadioStation)
  S.radio_stations = list
  S.radio_at = now
  return list, nil
end

local function radio_station_by_id(id)
  local stations, err = radio_stations(false)
  if err then return nil, err end
  local sid = tostring(id or "")
  for _, st in ipairs(stations or {}) do
    if tostring(st.id or st.ID or "") == sid then return st end
  end
  return nil, "Радиостанция не найдена."
end

local function radio_station_by_name(name)
  local stations, err = radio_stations(false)
  if err then return nil, err end
  local q = maze(tostring(name or ""))
  local exact, best = nil, nil
  for _, st in ipairs(stations or {}) do
    local n = maze(tostring(st.name or st.Name or ""))
    if q ~= "" and n == q then exact = st end
    if not best and q ~= "" and (n:find(q, 1, true) or q:find(n, 1, true)) then best = st end
  end
  return exact or best, nil
end

local function radio_track(station)
  if type(station) ~= "table" then return nil end
  local id = tostring(station.id or station.ID or "")
  local name = tostring(station.name or station.Name or "Радио")
  local url = tostring(station.streamUrl or station.StreamUrl or "")
  local home = tostring(station.homePageUrl or station.HomePageUrl or "")
  local cover = tostring(station.coverArt or station.CoverArt or "")
  if cover ~= "" and not cover:match("^https?://") and not cover:match("^data:") then
    cover = subsonic_url("/rest/getCoverArt.view", "id=" .. jarvis.urlencode(cover) .. "&size=300")
  end
  return {
    ID = "radio:" .. id,
    Id = "radio:" .. id,
    id = "radio:" .. id,
    Title = name,
    title = name,
    Artist = "Радио",
    artist = "Радио",
    author = "Радио",
    Album = "",
    album = "",
    Duration = 0,
    duration = 0,
    cover = cover,
    Cover = cover,
    Art = cover,
    art = cover,
    Thumb = cover,
    thumb = cover,
    ref = id,
    Ref = id,
    nd_song_id = "",
    source = "homemusic-navidrome",
    owned = false,
    radio_id = id,
    radio_url = url,
    radio_home = home,
  }
end

local function radio_list_text()
  local stations, err = radio_stations(false)
  if err then return err end
  if not stations or #stations == 0 then return "На сервере Navidrome нет радиостанций." end
  local lines = {}
  for i, st in ipairs(stations) do
    local name = tostring(st.name or st.Name or "станция")
    local url = tostring(st.streamUrl or st.StreamUrl or "")
    lines[#lines+1] = i .. ". " .. name .. (url ~= "" and (" — " .. url) or "")
  end
  return "Радиостанции Navidrome (" .. #stations .. "):\n" .. table.concat(lines, "\n")
end

local function play_radio(station_or_id_or_name, announce)
  local station = nil
  if type(station_or_id_or_name) == "table" then
    station = station_or_id_or_name
  else
    local key = tostring(station_or_id_or_name or "")
    if key == "" then
      local stations, err = radio_stations(false)
      if err then return nil, err end
      if not stations or #stations == 0 then return nil, "На сервере Navidrome нет радиостанций." end
      if #stations == 1 then station = stations[1]
      else return nil, "Найдено " .. #stations .. " станций. Скажите «включи радио <название>».\n" .. radio_list_text() end
    elseif key:match("^radio:") then
      station = radio_station_by_id(key:gsub("^radio:", ""))
    else
      local sid = radio_station_by_id(key)
      if sid then station = sid
      else
        local sn, serr = radio_station_by_name(key)
        if serr then return nil, serr end
        station = sn
      end
    end
  end
  if type(station) ~= "table" then return nil, "Радиостанция не найдена." end
  local id = tostring(station.id or station.ID or "")
  local name = tostring(station.name or station.Name or "Радио")
  local url = tostring(station.streamUrl or station.StreamUrl or "")
  if url == "" then return nil, "У радиостанции «" .. name .. "» нет ссылки на поток." end
  if S.wave_session then S.wave_session = nil end
  S.last_liked, S.last_mix = false, false
  S.wave_prefetching = false
  S.wave_prefetched = {}
  clear_live()
  local ok, res = pcall(jarvis.audio.play, url, {})
  if not ok then
    S.last_error = tostring(res)
    return nil, "Не удалось запустить радио: " .. tostring(res)
  end
  if type(res) == "table" and res.ok == false then
    S.last_error = tostring(res.error or "ошибка")
    return nil, "Радио не запустилось: " .. tostring(res.error or "ошибка")
  end
  local track = radio_track(station)
  hydrate_track_cover(track, true)
  S.current = track
  S.queue = { track }
  S.index = 1
  S.url = url
  S.playing = true
  S.paused = false
  S.pos = 0
  S.duration = 0
  S.last_error = ""
  S.live = true
  S.live_station_id = id
  S.live_station_name = name
  S.live_station_url = url
  return track, nil
end

local function make_track(s)
  local id = tostring(s.id or s.Id or s.ID or "")
  local cover = tostring(s.coverArt or s.cover or s.Cover or "")
  local ref = tostring(s.ref or s.Ref or "")
  local nd_id = tostring(s.nd_song_id or s.ndSongId or "")
  if nd_id == "" and id ~= "" then nd_id = id end
  local title = tostring(s.title or s.Title or "Трек")
  local artist = tostring(s.artist or s.Artist or "")
  local album = tostring(s.album or s.Album or "")
  local duration = tonumber(s.duration or s.Duration or 0) or 0
  if cover ~= "" and not cover:match("^https?://") and not cover:match("^data:") then
    cover = subsonic_url("/rest/getCoverArt.view", "id=" .. jarvis.urlencode(cover) .. "&size=300")
  elseif cover == "" and nd_id ~= "" then
    cover = subsonic_url("/rest/getCoverArt.view", "id=" .. jarvis.urlencode(nd_id) .. "&size=300")
  end
  return {
    ID = id,
    Id = id,
    id = id,
    Title = title,
    title = title,
    Artist = artist,
    artist = artist,
    author = artist,
    Album = album,
    album = album,
    Duration = duration,
    duration = duration,
    cover = cover,
    Cover = cover,
    Art = cover,
    art = cover,
    Thumb = cover,
    thumb = cover,
    ref = ref,
    Ref = ref,
    nd_song_id = nd_id,
    source = tostring(s.source or ""),
    owned = (s.owned == true),
  }
end

local function remote_state()
  local cur = S.current or {}
  local status = ""
  if S.current then
    local artist = tostring(cur.Artist or "")
    local base = (S.playing and "Играет «" or "На паузе «") .. tostring(cur.Title or "трек") .. "»"
    if artist ~= "" then status = base .. " — " .. artist else status = base end
  end
  return {
    playing = S.playing and true or false,
    active = (S.playing or S.paused) and true or false,
    paused = S.paused and true or false,
    ["repeat"] = false,
    cur = cur,
    pos = tonumber(S.pos or 0) or 0,
    status = status,
    skip_requested = S.skip_requested and true or false,
    last_error = tostring(S.last_error or ""),
  }
end

local function remember_pos()
  if jarvis.audio and jarvis.audio.state then
    local ok, st = pcall(jarvis.audio.state)
    if ok and type(st) == "table" and type(st.pos) == "number" then
      S.pos = st.pos
    end
  end
end

local function is_playable_track(song)
  if type(song) ~= "table" then return false end
  local nd = tostring(song.nd_song_id or song.id or song.Id or song.ID or "")
  -- Library tracks (with nd_song_id) are reliably playable via Navidrome.
  -- Catalog-only tracks depend on the Hub stream, which cannot carry the session cookie
  -- in this player, so they are treated as not playable here (see limitation below).
  return nd ~= ""
end

function play_song(song, start_sec)
  if type(song) ~= "table" then
    return nil, "Не удалось выбрать трек."
  end
  clear_live()
  local c = cfg()
  local nd_id = tostring(song.nd_song_id or song.id or song.Id or song.ID or "")
  if nd_id == "" then
    local sid = tostring(song.id or song.Id or song.ID or "")
    if sid ~= "" then nd_id = sid end
  end
  local ref = tostring(song.ref or song.Ref or "")
  local url = nil
  if nd_id ~= "" then
    url = stream_url(nd_id)
  elseif ref ~= "" then
    -- Attempt Hub stream. Limitation: the player cannot send the hm_session cookie,
    -- so this URL usually fails without cookie support; we still try it.
    url = c.hub:gsub("/+$", "") .. "/api/listen/stream?ref=" .. jarvis.urlencode(ref)
  end
  if not url then
    return nil, "Трек не воспроизводим: нет источника (нет nd_song_id/ref)."
  end
  local duration = tonumber(song.duration or song.Duration or 0) or 0
  local ok, res = pcall(jarvis.audio.play, url, { start_sec = start_sec or 0, duration = duration })
  if not ok then
    return nil, "Не удалось запустить воспроизведение: " .. tostring(res)
  end
  if type(res) == "table" and res.ok == false then
    return nil, "Воспроизведение не запустилось: " .. tostring(res.error or "ошибка")
  end
  S.current = make_track(song)
  hydrate_track_cover(S.current, true)
  local nidx = (tonumber(S.index) or 0) + 1
  local nq = S.queue and S.queue[nidx]
  if type(nq) == "table" then
    local nt = make_track(nq)
    local nurl = track_cover_url(nt)
    if nurl ~= "" and not nurl:match("^data:") then cover_data_uri(nurl) end
  end
  S.url = url
  S.playing = true
  S.paused = false
  S.pos = start_sec or 0
  S.duration = duration
  S.last_error = ""
  if S.wave_session then
    local r = tostring(song.ref or "")
    if r ~= "" then
      local nq = {}
      for _, q in ipairs(S.wave_queued or {}) do if q ~= r then nq[#nq+1] = q end end
      S.wave_queued = nq
    end
  end
  return S.current, nil
end

function queue_songs(songs, start_index)
  S.queue = songs or {}
  S.index = start_index or 1
  S.no_repeat = false
  S.skip_requested = false
  S.autowave_seed = nil
end

local function hub_track_to_song(t)
  if type(t) ~= "table" then return nil end
  local nd = t.nd_song_id
  local ref = t.ref
  -- A track is usable only if it has a library id (Navidrome) or a catalog ref (Hub stream).
  if (nd == nil or tostring(nd) == "") and (ref == nil or tostring(ref) == "") then return nil end
  local nd_id = (nd ~= nil and tostring(nd) ~= "") and tostring(nd) or ""
  local cover = tostring(t.cover_url or t.cover_small_url or t.cover or "")
  return {
    id = nd_id,                 -- Navidrome song id when owned; empty for catalog-only tracks
    nd_song_id = nd_id,
    source = tostring(t.source or ""),
    owned = (t.owned == true),
    title = tostring(t.title or "Трек"),
    artist = tostring(t.artist or ""),
    album = tostring(t.album_title or t.album or ""),
    duration = tonumber(t.duration_s or t.duration or 0) or 0,
    ref = (ref ~= nil) and tostring(ref) or "",
    cover = cover,
    Cover = cover,
    Art = cover,
    art = cover,
    Thumb = cover,
    thumb = cover,
    coverArt = cover,
  }
end

function maze(s)
  return jarvis.normalize(tostring(s or ""))
end

local function is_plain_music(q)
  local plain = maze(q)
  local fillers = {
    "включи", "поставь", "запусти", "вруби", "сыграй", "давай", "пожалуйста",
    "мою", "мне", "какую", "нибудь", "домашнюю", "из", "homemusic", "navidrome",
    "музыка", "музыку", "музычка", "music",
  }
  for _, w in ipairs(fillers) do
    plain = plain:gsub(w, "")
  end
  plain = plain:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  return plain == ""
end

local function play_liked()
  clear_live()
  local songs, err = starred_songs()
  if err then return nil, err end
  if #songs == 0 then return nil, "В «Понравившихся» пока нет треков." end
  S.last_liked = true
  S.last_mix = false
  S.wave_session = nil
  S.wave_prefetching = false
  S.wave_prefetched = {}
  queue_songs(songs, 1)
  local tr, err2 = play_song(songs[1], 0)
  if err2 then return nil, err2 end
  return tr, nil
end

local function play_playlist_by_id(id)
  clear_live()
  local songs, name = playlist_songs(id)
  if not songs then return nil, "Плейлист не найден." end
  if #songs == 0 then return nil, "Плейлист пуст." end
  S.last_liked = false
  S.last_mix = false
  S.wave_session = nil
  S.wave_prefetching = false
  S.wave_prefetched = {}
  S.last_playlist_id = id
  S.last_playlist_name = name
  queue_songs(songs, 1)
  local tr, err2 = play_song(songs[1], 0)
  if err2 then return nil, err2 end
  return tr, nil
end

local function play_playlist_by_name(query)
  local q = maze(query)
  q = q:gsub("^включи%s+", ""):gsub("^поставь%s+", ""):gsub("^запусти%s+", "")
  q = q:gsub("^плейлист%s+", ""):gsub("^%s+", ""):gsub("%s+$", "")
  if q == "" then
    return nil, "Какой плейлист включить? Скажите «включи плейлист» и название."
  end
  local pls, err = list_playlists()
  if err then return nil, err end
  if #pls == 0 then return nil, "Плейлистов нет." end
  local best, exact = nil, nil
  for _, p in ipairs(pls) do
    local n = maze(p.name or "")
    if n == q then exact = p end
    if not best and (n:find(q, 1, true) or q:find(n, 1, true)) then best = p end
  end
  local pick = exact or best
  if not pick then
    local names = {}
    for i = 1, math.min(#pls, 8) do names[#names+1] = "«" .. tostring(pls[i].name or "?") .. "»" end
    return nil, "Плейлист «" .. query .. "» не найден. Есть: " .. table.concat(names, ", ") .. "."
  end
  return play_playlist_by_id(tostring(pick.id))
end

local function play_mix_day()
  clear_live()
  local data, err = hub_json("GET", "/api/mixes/today")
  if err then return nil, err end
  local mix = data.mix
  if type(mix) ~= "table" then
    if data.onboarding then
      return nil, "Микс дня ещё не настроен: сначала выберите любимых исполнителей в HomeMusic."
    end
    if data.building then
      return nil, "Микс дня сейчас собирается. Попробуйте чуть позже."
    end
    return nil, "Микс дня пока не готов."
  end
  local songs = {}
  local pid = mix.nd_playlist_id
  if pid and tostring(pid) ~= "" then
    local pl_songs = playlist_songs(tostring(pid))
    if pl_songs then songs = pl_songs end
  end
  if #songs == 0 then
    for _, t in ipairs(mix.tracks or {}) do
      local s = hub_track_to_song(t)
      if s and is_playable_track(s) then songs[#songs+1] = s end
    end
  end
  if #songs == 0 then return nil, "В миксе дня пока нет треков из библиотеки." end
  S.last_liked = false
  S.last_mix = true
  S.wave_session = nil
  S.wave_prefetching = false
  S.wave_prefetched = {}
  S.last_playlist_id = pid and tostring(pid) or nil
  S.last_playlist_name = mix.title and tostring(mix.title) or "Микс дня"
  queue_songs(songs, 1)
  local tr, err2 = play_song(songs[1], 0)
  if err2 then return nil, err2 end
  return tr, nil
end

local function play_wave(seed_song)
  clear_live()
  local body = { client = "yajarvis", origin = "home_card" }
  if type(seed_song) == "table" then
    local sid = tostring(seed_song.nd_song_id or seed_song.id or seed_song.Id or seed_song.ID or "")
    local ref = tostring(seed_song.ref or seed_song.Ref or "")
    if sid ~= "" then
      body.seed = { nd_song_id = sid }
    elseif ref ~= "" then
      body.seed = { ref = ref }
    end
  end
  local data, err = hub_json("POST", "/api/wave/start", body)
  if err then return nil, err end
  if type(data) ~= "table" or not data.session_id then
    return nil, "HomeMusic не вернул сессию «Моей волны»."
  end
  local songs = {}
  for _, t in ipairs(data.tracks or {}) do
    local s = hub_track_to_song(t)
    if s and is_playable_track(s) then songs[#songs+1] = s end
  end
  if #songs == 0 then return nil, "«Моя волна» не вернула треков из библиотеки." end
  S.last_liked = false
  S.last_mix = false
  S.wave_session = tostring(data.session_id)
  S.wave_title = tostring(data.title or "Моя волна")
  S.last_playlist_id = nil
  S.last_playlist_name = S.wave_title
  queue_songs(songs, 1)
  local tr, err2 = play_song(songs[1], 0)
  if err2 then return nil, err2 end
  S.wave_played = jarvis.json.decode("[]")
  S.wave_queued = jarvis.json.decode("[]")
  S.wave_prefetching = false
  S.wave_prefetched = {}
  if S.wave_session then wave_append_event("start") end
  for i = 2, #songs do
    local r = tostring(songs[i].ref or "")
    if r ~= "" then S.wave_queued[#S.wave_queued+1] = r end
  end
  return tr, nil
end

local function wave_next_batch(timeout_ms)
  timeout_ms = tonumber(timeout_ms) or 3000
  if not S.wave_session then return nil, "Сессия «Моей волны» не активна." end
  local last_err = nil
  for attempt = 1, 2 do
    local played = (type(S.wave_played) == "table" and #S.wave_played > 0) and S.wave_played or jarvis.json.decode("[]")
  local queued = (type(S.wave_queued) == "table" and #S.wave_queued > 0) and S.wave_queued or jarvis.json.decode("[]")
  local data, err = hub_json("POST", "/api/wave/" .. jarvis.urlencode(S.wave_session) .. "/next",
      { played = played, queued = queued }, timeout_ms)
    if err then
      last_err = err
      S.last_error = tostring(err)
    else
      local songs = {}
      for _, t in ipairs(data.tracks or {}) do
        local s = hub_track_to_song(t)
        if s then songs[#songs+1] = s end
      end
      local playable = {}
      for _, s in ipairs(songs) do
        if is_playable_track(s) then playable[#playable+1] = s end
      end
      if #playable > 0 then
        S.wave_played = jarvis.json.decode("[]")
        S.wave_queued = jarvis.json.decode("[]")
        for i = 2, #playable do
          local r = tostring(playable[i].ref or "")
          if r ~= "" then S.wave_queued[#S.wave_queued+1] = r end
        end
        return playable, nil
      end
      S.last_error = "В продолжении «Моей волны» нет треков из библиотеки."
      return nil, S.last_error
    end
  end
  if last_err then S.last_error = tostring(last_err) end
  return nil, last_err or "В продолжении «Моей волны» нет треков из библиотеки."
end

local function track_key(s)
  if type(s) ~= "table" then return "" end
  local id = tostring(s.id or s.Id or s.ID or s.nd_song_id or s.ndSongId or "")
  local ref = tostring(s.ref or s.Ref or "")
  if id ~= "" then return "id:" .. id end
  if ref ~= "" then return "ref:" .. ref end
  return "title:" .. tostring(s.title or s.Title or "")
end

local function wave_prefetch()
  if not S.wave_session then return end
  if S.wave_prefetching then return end
  S.wave_prefetching = true
  -- queued refs = tracks not yet started (after current index)
  local qrefs = {}
  for i = (tonumber(S.index) or 0) + 1, #S.queue do
    local r = tostring(S.queue[i].ref or S.queue[i].Ref or "")
    if r ~= "" then qrefs[#qrefs+1] = r end
  end
  S.wave_queued = qrefs
  local songs, err = wave_next_batch()
  if err or type(songs) ~= "table" or #songs == 0 then
    S.wave_prefetching = false
    S.last_error = tostring(err or "Prefetch «Моей волны» не удался.")
    return
  end
  local seen = {}
  for _, q in ipairs(S.queue or {}) do seen[track_key(q)] = true end
  for _, sng in ipairs(songs) do
    local k = track_key(sng)
    if k ~= "" and not seen[k] then
      seen[k] = true
      S.queue[#S.queue+1] = sng
      S.wave_prefetched[#S.wave_prefetched+1] = sng
    end
  end
  -- rebuild queued refs after merge
  local nq = {}
  for i = (tonumber(S.index) or 0) + 1, #S.queue do
    local r = tostring(S.queue[i].ref or S.queue[i].Ref or "")
    if r ~= "" then nq[#nq+1] = r end
  end
  S.wave_queued = nq
  S.wave_prefetching = false
end

local function get_liked_ids(force, timeout_ms)
  local now = jarvis.now()
  if not force and S.liked_ids and (now - S.liked_at) < 10000 then
    return S.liked_ids
  end
  local ids = {}
  local data, err = hub_json("GET", "/api/starred", nil, timeout_ms or 8000)
  if not err and type(data) == "table" then
    for _, id in ipairs(data.song_ids or {}) do ids[#ids + 1] = tostring(id) end
  else
    local songs = starred_songs()
    if songs then
      for _, song in ipairs(songs) do
        if song.id then ids[#ids + 1] = tostring(song.id) end
      end
    end
  end
  S.liked_ids = ids
  S.liked_at = jarvis.now()
  return ids
end

local function id_in(list, id)
  for _, x in ipairs(list or {}) do if x == id then return true end end
  return false
end

local function current_track_info()
  if S.current and S.current.ID and tostring(S.current.ID) ~= "" then
    return tostring(S.current.ID), tostring(S.current.Title or ""), tostring(S.current.Artist or "")
  end
  return nil, "", ""
end

local function set_liked(id, title, artist, liked)
  local body = {
    song_ids = { id },
    unstar = not liked,
    client = "yajarvis",
    context = "yajarvis",
  }
  local _, err = hub_json("POST", "/api/star", body, 8000)
  if err then
    local path = liked and "/rest/star.view" or "/rest/unstar.view"
    local _, serr = subsonic_json(path, "id=" .. jarvis.urlencode(id))
    if serr then return nil, serr end
  end
  if liked then
    pcall(function()
      hub_json("DELETE", "/api/dislikes?nd_song_id=" .. jarvis.urlencode(id), nil, 5000)
    end)
  end
  S.liked_ids = nil
  get_liked_ids(true, 8000)
  return true
end

local function set_disliked(id, title, artist)
  local body = {
    nd_song_id = id,
    title = title or "",
    artist = artist or "",
    client = "yajarvis",
    context = "yajarvis",
  }
  local _, err = hub_json("POST", "/api/dislikes", body, 8000)
  if err then return nil, err end
  local ids = get_liked_ids(false, 5000)
  if id_in(ids, id) then
    set_liked(id, title, artist, false)
  end
  return true
end

local function clear_disliked(id)
  local _, err = hub_json("DELETE", "/api/dislikes?nd_song_id=" .. jarvis.urlencode(id), nil, 8000)
  if err then return nil, err end
  return true
end

local function play_query(query, autoplay)
  local q = tostring(query or ""):gsub("^%s+", ""):gsub("%s+$", "")
  local qn = maze(q)
  if qn:find("радио", 1, true) or qn:find("радиостанц", 1, true) then
    local name = qn:gsub("включи", ""):gsub("поставь", ""):gsub("запусти", "")
        :gsub("найди", ""):gsub("радиостанцию", ""):gsub("радиостанции", "")
        :gsub("радио", ""):gsub("^%s+", ""):gsub("%s+$", "")
    if name == "" then
      local tr, err = play_radio("")
      if err then return nil, err end
      return tr, nil
    end
    local tr, err = play_radio(name)
    if err then
      -- If exact station not found, show available stations instead of failing silently.
      local list = radio_list_text()
      if list and list ~= "" then return nil, err .. "\n" .. list end
      return nil, err
    end
    return tr, nil
  end
  if q == "" or autoplay or is_plain_music(q) then
    local songs, err = random_songs(10)
    if err then return nil, err end
    if #songs == 0 then return nil, "В библиотеке Navidrome ничего не найдено." end
    S.last_liked, S.last_mix, S.wave_session = false, false, nil
  S.wave_prefetching = false
  S.wave_prefetched = {}
    queue_songs(songs, 1)
    return play_song(songs[1], 0)
  end
  if qn:find("мою волну", 1, true) or qn:find("моя волна", 1, true)
      or qn == "волна" or qn == "волну" or qn:find("включи волну", 1, true)
      or qn:find("запусти волну", 1, true) then
    return play_wave()
  end
  if qn:find("микс дня", 1, true) or qn:find("мой микс", 1, true)
      or qn:find("микс на сегодня", 1, true) or qn == "микс" or qn == "включи микс" then
    return play_mix_day()
  end
  if qn:find("похож", 1, true) and false then
    return nil, "не используется"
  end
  if qn:find("понрав", 1, true) or qn:find("мне нравится", 1, true)
      or qn:find("любим", 1, true) or qn:find("избранн", 1, true)
      or qn:find("лайк", 1, true) then
    return play_liked()
  end
  if qn:find("плейлист", 1, true) then
    local name = qn:gsub("плейлист", ""):gsub("^%s+", ""):gsub("%s+$", "")
    return play_playlist_by_name(name)
  end
  if qn:find("альбом", 1, true) or qn:find("album", 1, true) then
    local name = qn:gsub("альбом", ""):gsub("album", "")
      :gsub("включи", ""):gsub("поставь", ""):gsub("запусти", ""):gsub("найди", "")
      :gsub("трек", ""):gsub("песню", ""):gsub("^%s+", ""):gsub("%s+$", "")
    if name == "" then name = q end
    return play_album_query(name)
  end
  if qn:find("исполнитель", 1, true) or qn:find("артист", 1, true)
      or qn:find("группа", 1, true) or qn:find("певец", 1, true)
      or qn:find("певица", 1, true) or qn:find("музыка", 1, true) then
    local name = qn:gsub("исполнитель", ""):gsub("артист", ""):gsub("группа", "")
      :gsub("певец", ""):gsub("певица", ""):gsub("музыка", "")
      :gsub("включи", ""):gsub("поставь", ""):gsub("запусти", ""):gsub("найди", "")
      :gsub("трек", ""):gsub("песню", ""):gsub("^%s+", ""):gsub("%s+$", "")
    if name == "" then name = q end
    return play_artist_query(name)
  end
  local clean = q:gsub("включи", ""):gsub("поставь", ""):gsub("запусти", "")
      :gsub("найди", ""):gsub("трек", ""):gsub("песню", "")
      :gsub("^%s+", ""):gsub("%s+$", "")
  if clean == "" then clean = q end
  local songs, err = search_tracks(clean, 10)
  if err then return nil, err end
  if #songs == 0 then
    local hs, herr = search_hub_tracks(clean, 10)
    if hs and #hs > 0 then
      songs = hs
    else
      return nil, "По запросу «" .. q .. "» ничего не найдено."
    end
  end
  S.last_liked, S.last_mix, S.wave_session = false, false, nil
  S.wave_prefetching = false
  S.wave_prefetched = {}
  queue_songs({ songs[1] }, 1)
  S.no_repeat = true
  S.autowave_seed = songs[1]
  return play_song(songs[1], 0)
end

local function extract_query(text)
  local t = tostring(text or "")
  t = t:gsub("включи", ""):gsub("поставь", ""):gsub("запусти", ""):gsub("найди", "")
  t = t:gsub("трек", ""):gsub("песню", "")
  t = t:gsub("^%s+", ""):gsub("%s+$", "")
  return t
end

local function search_and_play(query)
  local tr, err = play_query(query, false)
  if err then return err end
  if tr and tr.Artist ~= "" then
    return "Включаю: " .. tr.Title .. " — " .. tr.Artist .. "."
  end
  return "Включаю: " .. (tr and tr.Title or "трек") .. "."
end


function wave_append_event(kind)
  if not S.wave_session then return end
  local cur = S.current
  if type(cur) ~= "table" then return end
  local id = tostring(cur.Id or cur.id or "")
  local ref = tostring(cur.ref or cur.Ref or "")
  if ref == "" and id ~= "" then ref = "nd:" .. id end
  S.wave_event_counter = (S.wave_event_counter or 0) + 1
  local now_ms = tonumber(jarvis.now()) or 0
  local now_s = math.floor(now_ms / 1000)
  if now_s <= 0 then now_s = 0 end
  -- Convert Unix timestamp to UTC ISO-8601 without relying on os.* (not available in Jarvis Lua).
  local function iso_from_unix(t)
    if t < 0 then t = 0 end
    local days = math.floor(t / 86400)
    local rem = t % 86400
    local hour = math.floor(rem / 3600)
    local minute = math.floor((rem % 3600) / 60)
    local second = rem % 60
    local z = days + 719468
    local era = math.floor((z >= 0 and z or z - 146096) / 146097)
    local doe = z - era * 146097
    local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365.2425)
    local y = yoe + era * 400
    local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
    local mp = math.floor((5 * doy + 2) / 153)
    local d = doy - math.floor((153 * mp + 2) / 5) + 1
    local m = mp < 10 and (mp + 3) or (mp - 9)
    if m <= 2 then y = y + 1 end
    return string.format("%04d-%02d-%02dT%02d:%02d:%02dZ", y, m, d, hour, minute, second)
  end
  local ev = {
    event_id = "yj-" .. tostring(S.wave_session) .. "-" .. tostring(S.wave_event_counter),
    ts = iso_from_unix(now_s),
    kind = kind,
    context = "wave:" .. tostring(S.wave_session),
    client = "yajarvis",
  }
  if ref ~= "" then ev.ref = ref end
  if id ~= "" then ev.nd_song_id = id end
  local pos = tonumber(S.pos or 0) or 0
  local dur = tonumber(S.duration or cur.Duration or 0) or 0
  if kind == "finish" then
    ev.position_s = dur
  else
    ev.position_s = pos
  end
  if dur > 0 then ev.duration_s = dur end
  if type(S.wave_played) ~= "table" then S.wave_played = jarvis.json.decode("[]") end
  S.wave_played[#S.wave_played + 1] = ev
end

local function advance_queue()
  if S.advancing then
    local now = tonumber(jarvis.now()) or 0
    if S.advancing_since and (now - S.advancing_since) > 15000 then
      S.advancing = false
    else
      return
    end
  end
  S.advancing = true
  S.advancing_since = tonumber(jarvis.now()) or 0
  local skip_now = S.skip_requested
  local ok, err = pcall(function()
    if S.wave_session and S.current then
      wave_append_event(skip_now and "skip" or "finish")
    end
    if S.wave_session and not S.wave_prefetching then
      local _remaining = #S.queue - (tonumber(S.index) or 0) + 1
      if _remaining <= 2 then wave_prefetch() end
    end
    if #S.queue == 0 then
      S.playing = false
      S.paused = false
      S.skip_requested = false
      return
    end
    if S.index >= #S.queue then
      if S.wave_session then
        local songs, werr = wave_next_batch()
        if werr or #songs == 0 then
          S.playing = false
          S.paused = false
          S.last_error = werr or "Волна закончилась"
          S.skip_requested = false
          return
        end
        S.queue = songs
        S.index = 1
        S.skip_requested = false
        S.wave_prefetching = false
        S.wave_prefetched = {}
      elseif S.no_repeat then
        if S.autowave_seed then
          local seed = S.autowave_seed
          S.autowave_seed = nil
          S.no_repeat = false
          local _, werr = play_wave(seed)
          if werr then
            S.playing = false
            S.paused = false
            S.last_error = tostring(werr)
          end
          return
        end
        S.playing = false
        S.paused = false
        if not skip_now then S.skip_requested = false end
        return
      else
        S.index = 1
        S.skip_requested = false
      end
    else
      S.index = S.index + 1
      S.skip_requested = false
    end
    local attempts = 0
    while attempts < 5 do
      attempts = attempts + 1
      if #S.queue == 0 then break end
      if S.index < 1 or S.index > #S.queue then S.index = 1 end
      local song = S.queue[S.index]
      -- Skip unplayable (non-library) tracks without attempting playback.
      if not is_playable_track(song) then
        S.last_error = "Трек недоступен для воспроизведения (нет nd_song_id)."
        if S.index < #S.queue then
          S.index = S.index + 1
        elseif S.wave_session then
          local songs, werr = wave_next_batch()
          if werr or #songs == 0 then
            S.playing = false
            S.paused = false
            S.last_error = werr or S.last_error
            return
          end
          S.queue = songs
          S.index = 1
          S.wave_prefetching = false
          S.wave_prefetched = {}
        else
          S.playing = false
          S.paused = false
          return
        end
      else
        local _, perr = play_song(song, 0)
        if not perr then
          S.last_error = ""
          if S.wave_session then wave_append_event("start") end
          return
        end
        S.last_error = perr
        if S.index < #S.queue then
          S.index = S.index + 1
        elseif S.wave_session then
          local songs, werr = wave_next_batch()
          if werr or #songs == 0 then
            S.playing = false
            S.paused = false
            S.last_error = werr or perr
            return
          end
          S.queue = songs
          S.index = 1
          S.wave_prefetching = false
          S.wave_prefetched = {}
        else
          S.playing = false
          S.paused = false
          return
        end
      end
    end
    S.playing = false
    S.paused = false
  end)
  S.advancing = false
  S.advancing_since = nil
  if not ok then
    S.playing = false
    S.last_error = tostring(err)
  end
end

local function watch_tick()
  if S.live then
    if S.paused then
      S.playing = false
      return
    end
    local ok, st = pcall(jarvis.audio.state)
    if ok and type(st) == "table" then
      S.playing = (st.playing == true) or (st.buffering == true)
      if type(st.pos) == "number" then S.pos = st.pos end
      if type(st.error) == "string" and st.error ~= "" then S.last_error = st.error end
    end
    return
  end
  if S.advancing then
    local now = tonumber(jarvis.now()) or 0
    if S.advancing_since and (now - S.advancing_since) > 15000 then
      S.advancing = false
      S.advancing_since = nil
    else
      return
    end
  end
  if not S.playing or S.paused or S.advancing or not S.current then return end
  local ok, st = pcall(jarvis.audio.state)
  if not ok or type(st) ~= "table" then return end
  local ended = st.ended == true
  local stopped = st.active == false and st.playing == false and st.buffering ~= true
  local failed = type(st.error) == "string" and st.error ~= ""
  local near_end = false
  if type(st.pos) == "number" and type(st.dur) == "number" and st.dur > 0 then
    near_end = st.pos >= st.dur - 1.5
  end
  if ended or stopped or failed or near_end then
    advance_queue()
    return
  end
  -- Prefetch only while comfortably playing; keep network calls short to avoid timer timeout.
  if S.wave_session and not S.wave_prefetching then
    local remaining = #S.queue - (tonumber(S.index) or 0) + 1
    if remaining <= 2 and #S.queue > 0 then
      local pok, perr = pcall(wave_prefetch)
      if not pok then
        S.wave_prefetching = false
        S.last_error = tostring(perr)
      end
    end
  end
end

local function ensure_watcher()
  if S.watch_timer ~= nil then return end
  if not jarvis.timers or not jarvis.timers.every then return end
  S.watch_timer = jarvis.timers.every(1000, watch_tick)
end

local function list_tracks(query, count)
  count = count or 8
  local songs, err
  if query == "" then
    songs, err = random_songs(count)
  else
    songs, err = search_tracks(query, count)
  end
  if err then return err end
  if #songs == 0 then return "Ничего не найдено." end
  local lines = {}
  for i = 1, math.min(#songs, count) do
    local t = songs[i]
    local title = tostring(t.title or "без названия")
    local artist = tostring(t.artist or "")
    if artist ~= "" then lines[#lines+1] = i .. ". " .. title .. " — " .. artist
    else lines[#lines+1] = i .. ". " .. title end
  end
  return "Найдено треков: " .. #songs .. ".\n" .. table.concat(lines, "\n")
end

local function list_playlists_text()
  local pls, err = list_playlists()
  if err then return err end
  if #pls == 0 then return "Плейлистов нет." end
  local lines = {}
  for i = 1, math.min(#pls, 15) do
    lines[#lines+1] = i .. ". " .. tostring(pls[i].name or "?")
  end
  return "Ваши плейлисты:\n" .. table.concat(lines, "\n")
end

local function arr(t)
  if type(t) ~= "table" or #t == 0 then
    return jarvis.json.decode("[]")
  end
  return t
end

local function handle_music(req)
  ensure_watcher()
  if S.advancing then
    local now = tonumber(jarvis.now()) or 0
    if (not S.advancing_since) or (now - S.advancing_since) > 15000 then
      S.advancing = false
      S.advancing_since = nil
    end
  end
  local op = tostring(req and req.op or "")
  local args = (req and type(req.args) == "table") and req.args or {}

  if op == "play" then
    local tr, err = play_query(tostring(args.query or ""), args.autoplay == true)
    if err then return { error = err, state = remote_state() } end
    return { value = tr, state = remote_state() }
  elseif op == "play_liked" then
    local tr, err = play_liked()
    if err then return { error = err, state = remote_state() } end
    return { value = tr, state = remote_state() }
  elseif op == "play_playlist" then
    local id = tostring(args.id or "")
    local name = tostring(args.query or "")
    local tr, err
    if id == "radio" then
      tr, err = play_radio("")
    elseif id ~= "" then
      tr, err = play_playlist_by_id(id)
    else
      tr, err = play_playlist_by_name(name)
    end
    if err then return { error = err, state = remote_state() } end
    return { value = tr, state = remote_state() }
  elseif op == "play_album" then
    local id = tostring(args.id or args.query or "")
    local q = tostring(args.query or "")
    local tr, err
    if id ~= "" and id ~= q then
      local songs, aerr, aname, aartist = album_songs(id)
      if aerr then return { error = aerr, state = remote_state() } end
      if not songs or #songs == 0 then return { error = "В альбоме нет треков.", state = remote_state() } end
      S.last_liked, S.last_mix, S.wave_session = false, false, nil
      S.wave_prefetching = false
      S.wave_prefetched = {}
      queue_songs(songs, 1)
      tr, err = play_song(songs[1], 0)
    else
      tr, err = play_album_query(q ~= "" and q or id)
    end
    if err then return { error = err, state = remote_state() } end
    return { value = tr, state = remote_state() }
  elseif op == "play_artist" then
    local q = tostring(args.query or "")
    local tr, err = play_artist_query(q)
    if err then return { error = err, state = remote_state() } end
    return { value = tr, state = remote_state() }
  elseif op == "play_id" then
    local id = tostring(args.id or "")
    if id == "" then return { error = "Не указан трек", state = remote_state() } end
    if id:match("^radio:") then
      local tr, err = play_radio(id)
      if err then return { error = err, state = remote_state() } end
      return { value = tr, state = remote_state() }
    end
    local sr, err = subsonic_json("/rest/getSong.view", "id=" .. jarvis.urlencode(id))
    if err then return { error = err, state = remote_state() } end
    local song = sr.song
    if type(song) ~= "table" then return { error = "Трек не найден", state = remote_state() } end
    S.last_liked = false
    S.last_mix = false
    S.wave_session = nil
  S.wave_prefetching = false
  S.wave_prefetched = {}
    queue_songs({ song }, 1)
    S.no_repeat = true
    S.autowave_seed = song
    local tr, perr = play_song(song, 0)
    if perr then return { error = perr, state = remote_state() } end
    return { value = tr, state = remote_state() }
  elseif op == "propose" then
    return { error = "не поддерживается", state = remote_state() }
  elseif op == "state" then
    return { state = remote_state() }
  elseif op == "snapshot" then
    local pos = tonumber(S.pos or 0) or 0
    local dur = tonumber(S.duration or 0) or 0
    if S.current then
      if S.playing and not S.paused then
        local ok, ast = pcall(jarvis.audio.state)
        if ok and type(ast) == "table" then
          if type(ast.pos) == "number" and ast.pos >= 0 then
            pos = ast.pos
            S.pos = pos
          end
          if type(ast.dur) == "number" and ast.dur > 0 then
            dur = ast.dur
          end
        end
      end
      if dur <= 0 and type(S.duration) == "number" and S.duration > 0 then
        dur = S.duration
      end
      if dur <= 0 and type(S.current.Duration) == "number" and S.current.Duration > 0 then
        dur = S.current.Duration
      end
    end
    local st = remote_state()
    st.pos = pos
    local queue_items = {}
    for _, q in ipairs(S.queue or {}) do
      local t = make_track(q)
      local qcover = cached_cover_url(t.cover) or t.cover
      queue_items[#queue_items+1] = {
        id = t.ID,
        title = t.Title,
        artist = t.Artist,
        album = t.Album,
        duration = t.Duration,
        cover = qcover,
        Cover = qcover,
        Art = qcover,
        art = qcover,
        Thumb = qcover,
        thumb = qcover,
        albumId = tostring(q.albumId or ""),
        artistId = tostring(q.artistId or ""),
        suffix = tostring(q.suffix or ""),
        bitrate = tonumber(q.bitrate or 0) or 0,
      }
    end
    local qindex = (tonumber(S.index or 0) or 0) - 1
    if qindex < 0 then qindex = 0 end
    local liked = get_liked_ids(false, 1500)
    return {
      value = {
        source = "homemusic-navidrome",
        source_name = "HomeMusic (Navidrome)",
        playing = st.playing,
        paused = st.paused,
        active = st.active,
        ["repeat"] = false,
        track = st.cur,
        pos = pos,
        dur = dur,
        status = st.status,
        history = arr({}),
        next = arr({}),
        prev = arr({}),
        queue = arr(queue_items),
        queue_index = qindex,
        can_reorder = #queue_items > 0,
        can_like = true,
        liked_ids = arr(liked),
        skip_requested = S.skip_requested and true or false,
        last_error = tostring(S.last_error or ""),
      },
      state = st,
    }
  elseif op == "pause" then
    remember_pos()
    pcall(jarvis.audio.stop)
    S.playing = false
    S.paused = S.current ~= nil
    S.advancing = false
    S.advancing_since = nil
    return { value = true, state = remote_state() }
  elseif op == "resume" then
    if S.current and S.paused then
      if S.live and S.live_station_id then
        local tr, err = play_radio(S.live_station_id)
        if err then return { error = err, state = remote_state() } end
        return { value = tr, state = remote_state() }
      end
      local start = S.pos or 0
      local cur = S.current
      local song = { id = cur.Id, title = cur.Title, artist = cur.Artist, album = cur.Album, duration = cur.Duration, coverArt = cur.cover, ref = cur.ref or cur.Ref, nd_song_id = cur.nd_song_id, source = cur.source, owned = cur.owned }
      local tr, err = play_song(song, start)
      if err then return { error = err, state = remote_state() } end
      return { value = tr, state = remote_state() }
    end
    return { state = remote_state() }
  elseif op == "stop" then
    pcall(jarvis.audio.stop)
    clear_live()
    S.playing = false
    S.paused = false
    S.pos = 0
    S.advancing = false
    S.advancing_since = nil
    S.skip_requested = false
    return { value = true, state = remote_state() }
  elseif op == "seek" then
    if not S.current then return { error = "Сейчас ничего не играет.", state = remote_state() } end
    if S.live then return { error = "Перемотка недоступна для радио.", state = remote_state() } end
    local target = tonumber(args.delta or 0) or 0
    if args.abs ~= true then
      target = (tonumber(S.pos or 0) or 0) + target
    end
    if target < 0 then target = 0 end
    local dur = tonumber(S.duration or S.current.Duration or 0) or 0
    if dur > 0 and target > dur - 0.2 then target = math.max(0, dur - 0.2) end
    local cur = S.current
    local song = { id = cur.Id, title = cur.Title, artist = cur.Artist, album = cur.Album, duration = cur.Duration, coverArt = cur.cover, ref = cur.ref or cur.Ref, nd_song_id = cur.nd_song_id, source = cur.source, owned = cur.owned }
    local tr, serr = play_song(song, target)
    if serr then return { error = serr, state = remote_state() } end
    return { value = tr, state = remote_state() }
  elseif op == "queue_play" then
    if S.live then return { error = "Для радио выбор трека из очереди недоступен.", state = remote_state() } end
    local idx = tonumber(args.index)
    if idx == nil then return { error = "Неверный номер в очереди.", state = remote_state() } end
    local pos = math.floor(idx) + 1
    if #S.queue == 0 or pos < 1 or pos > #S.queue then
      return { error = "В очереди нет такого трека.", state = remote_state() }
    end
    local expected = tostring(args.expected or "")
    local song = S.queue[pos]
    if expected ~= "" and tostring(song.id or "") ~= expected then
      return { error = "Очередь изменилась.", state = remote_state() }
    end
    S.index = pos
    local tr, perr = play_song(song, 0)
    if perr then return { error = perr, state = remote_state() } end
    return { value = tr, state = remote_state() }
  elseif op == "next" or op == "prev" then
    if S.live then
      local stations, rerr = radio_stations(false)
      if rerr then return { error = rerr, state = remote_state() } end
      if not stations or #stations < 2 then
        return { error = "Других радиостанций нет.", state = remote_state() }
      end
      local idx = 1
      for i, st in ipairs(stations) do
        if tostring(st.id or st.ID or "") == tostring(S.live_station_id or "") then idx = i end
      end
      if op == "next" then
        idx = idx % #stations + 1
      else
        idx = idx - 1
        if idx < 1 then idx = #stations end
      end
      local tr, perr = play_radio(stations[idx])
      if perr then return { error = perr, state = remote_state() } end
      return { value = tr, state = remote_state() }
    end
    if S.wave_session and S.current then wave_append_event("skip") end
    if op == "next" then
      if S.index >= #S.queue then
        if S.wave_session then
          local songs, err = wave_next_batch(4000)
          if err then return { error = err, state = remote_state() } end
          S.queue = songs
          S.index = 1
          S.wave_prefetching = false
          S.wave_prefetched = {}
        else
          S.index = 1
        end
      else
        S.index = S.index + 1
      end
    else
      if S.index <= 1 then S.index = #S.queue else S.index = S.index - 1 end
    end
    if #S.queue == 0 then return { error = "очередь пуста", state = remote_state() } end
    local tr, err = play_song(S.queue[S.index], 0)
    if err then return { error = err, state = remote_state() } end
    return { value = tr, state = remote_state() }
  elseif op == "enqueue" then
    if S.live then return { error = "Для радио добавление в очередь недоступно.", state = remote_state() } end
    local songs, err = search_tracks(tostring(args.query or ""), 10)
    if err then return { error = err, state = remote_state() } end
    if #songs == 0 then return { error = "ничего не найдено", state = remote_state() } end
    for _, s in ipairs(songs) do S.queue[#S.queue+1] = s end
    return { value = hydrate_track_cover(make_track(songs[1]), true), state = remote_state() }
  elseif op == "search" then
    local q = tostring(args.query or "")
    local songs, err = search_tracks(q, 10)
    if err then return { error = err, state = remote_state() } end
    local tracks = {}
    for _, s in ipairs(songs) do tracks[#tracks+1] = make_track(s) end
    if #tracks == 0 then
      local hs = select(1, search_hub_tracks(q, 10))
      for _, s in ipairs(hs or {}) do tracks[#tracks+1] = make_track(s) end
    end
    hydrate_cover_list(tracks, 10, 1500)
    return { value = { tracks = tracks }, state = remote_state() }
  elseif op == "library" then
    local pls = {}
    local got = list_playlists()
    if got then
      for _, p in ipairs(got) do
        pls[#pls+1] = { ID = tostring(p.id), Title = tostring(p.name or "Плейлист"), Count = tonumber(p.songCount or 0) or 0 }
      end
    end
    local sections = {
      { id = "liked", label = "Понравившиеся", icon = "heart", kind = "playlist" },
      { id = "mix-today", label = "Микс дня", icon = "play", kind = "mix" },
      { id = "wave", label = "Моя волна", icon = "music", kind = "wave" },
    }
    local rstations, rerr = radio_stations(false)
    if not rerr and type(rstations) == "table" and #rstations > 0 then
      sections[#sections+1] = { id = "radio", label = "Радио", icon = "radio", kind = "playlist", count = #rstations }
    end
    return {
      value = {
        liked = false,
        liked_count = 0,
        sections = sections,
        playlists = pls,
        albums = {},
        artists = {},
      },
      state = remote_state(),
    }
  elseif op == "playlist_items" then
    local id = tostring(args.id or "")
    local tracks = {}
    local title = ""
    if id == "liked" then
      local songs, err = starred_songs()
      if err then return { error = err, state = remote_state() } end
      for _, s in ipairs(songs) do tracks[#tracks+1] = make_track(s) end
      title = "Понравившиеся"
    elseif id == "mix-today" then
      local data, err = hub_json("GET", "/api/mixes/today")
      if err then return { error = err, state = remote_state() } end
      local mix = data.mix or {}
      title = tostring(mix.title or "Микс дня")
      if mix.nd_playlist_id and tostring(mix.nd_playlist_id) ~= "" then
        local songs = playlist_songs(tostring(mix.nd_playlist_id))
        if songs then for _, s in ipairs(songs) do tracks[#tracks+1] = make_track(s) end end
      end
      if #tracks == 0 then
        for _, t in ipairs(mix.tracks or {}) do
          local s = hub_track_to_song(t)
          if s then tracks[#tracks+1] = make_track(s) end
        end
      end
    elseif id == "wave" then
      if S.wave_session then
        title = S.wave_title or "Моя волна"
        for _, s in ipairs(S.queue) do tracks[#tracks+1] = make_track(s) end
      else
        return { value = { items = {}, tracks = {}, title = "Моя волна" }, state = remote_state() }
      end
    elseif id == "radio" then
      title = "Радио"
      local stations, rerr = radio_stations(false)
      if not rerr and type(stations) == "table" then
        for _, st in ipairs(stations) do
          local tr = radio_track(st)
          if tr then tracks[#tracks+1] = tr end
        end
      end
    elseif id ~= "" then
      local songs, name = playlist_songs(id)
      if songs then
        title = tostring(name or "")
        for _, s in ipairs(songs) do tracks[#tracks+1] = make_track(s) end
      end
    end
    hydrate_cover_list(tracks, 30, 1500)
    return { value = { items = tracks, tracks = tracks, title = title }, state = remote_state() }
  elseif op == "like" then
    if S.live then return { error = "Для радио лайки недоступны.", state = remote_state() } end
    local id, title, artist = current_track_info()
    if type(args) == "table" then
      local aid = args.id or args.ID
      if aid and tostring(aid) ~= "" then
        id = tostring(aid)
        title = tostring(args.title or args.Title or title)
        artist = tostring(args.author or args.Artist or artist)
      end
    end
    if not id then return { error = "Сейчас ничего не играет.", state = remote_state() } end
    local liked = args.liked ~= false
    local already = id_in(get_liked_ids(false, 5000), id)
    if liked and already then
      return { value = { liked = true, id = id }, state = remote_state() }
    end
    if (not liked) and (not already) then
      return { value = { liked = false, id = id }, state = remote_state() }
    end
    local _, err = set_liked(id, title, artist, liked)
    if err then return { error = err, state = remote_state() } end
    return { value = { liked = liked, id = id }, state = remote_state() }
  elseif op == "dislike" then
    if S.live then return { error = "Для радио дизлайки недоступны.", state = remote_state() } end
    local id, title, artist = current_track_info()
    if not id then return { error = "Сейчас ничего не играет.", state = remote_state() } end
    local _, err = set_disliked(id, title, artist)
    if err then return { error = err, state = remote_state() } end
    S.skip_requested = true
    advance_queue()
    return { value = { disliked = true, id = id }, state = remote_state() }
  elseif op == "repeat" then
    return { state = remote_state() }
  elseif op == "volume" then
    return { value = true, state = remote_state() }
  elseif op == "related" then
    return { value = { track = S.current or {} }, state = remote_state() }
  else
    return { state = remote_state() }
  end
end

return {
  init = function()
    ensure_watcher()
    jarvis.status("HomeMusic готов")
  end,

  configure = function(settings)
    ensure_watcher()
    jarvis.status("Настройки HomeMusic применены")
  end,

  command = function(text)
    ensure_watcher()
    local t = jarvis.normalize(tostring(text or ""))
    if t:find("какие плейлисты", 1, true) or t:find("список плейлистов", 1, true) or t:find("мои плейлисты", 1, true) then
      return list_playlists_text()
    end
    local function rating_reply(kind)
      local id, title, artist = current_track_info()
      if not id then return "Сейчас ничего не играет." end
      local liked = id_in(get_liked_ids(false, 5000), id)
      local ok, err
      if kind == "like" then
        if liked then return "Этот трек уже в понравившихся." end
        ok, err = set_liked(id, title, artist, true)
      elseif kind == "unlike" then
        if not liked then return "Этот трек не в понравившихся." end
        ok, err = set_liked(id, title, artist, false)
      elseif kind == "dislike" then ok, err = set_disliked(id, title, artist)
      elseif kind == "undislike" then ok, err = clear_disliked(id) end
      if err then return err end
      if kind == "like" then return "Лайк поставлен." end
      if kind == "unlike" then return "Лайк убран." end
      if kind == "dislike" then
        S.skip_requested = true
        advance_queue()
        return "Дизлайк поставлен, переключаю трек."
      end
      return "Дизлайк убран."
    end
    if t:find("убери дизлайк", 1, true) or t:find("сними дизлайк", 1, true)
        or t:find("удали дизлайк", 1, true) or t:find("убери из дизлайков", 1, true) then
      return rating_reply("undislike")
    end
    if t == "дизлайк" or t:find("поставь дизлайк", 1, true) or t:find("дизлайкни", 1, true)
        or t:find("не нравится этот трек", 1, true) or t:find("не нравится эта песня", 1, true)
        or t:find("мне не нравится этот трек", 1, true) or t:find("мне не нравится эта песня", 1, true) then
      return rating_reply("dislike")
    end
    if t:find("убери лайк", 1, true) or t:find("сними лайк", 1, true)
        or t:find("удали лайк", 1, true) or t:find("убери из лайков", 1, true)
        or t:find("убери из понравившихся", 1, true) or t:find("удали из понравившихся", 1, true)
        or t:find("удали из лайков", 1, true) then
      return rating_reply("unlike")
    end
    if t == "лайк" or t == "поставь лайк" or t:find("поставь лайк", 1, true)
        or t:find("лайкни", 1, true) or t:find("нравится этот трек", 1, true)
        or (t:find("добавь", 1, true) and (t:find("лайк", 1, true) or t:find("понрав", 1, true))) then
      return rating_reply("like")
    end
    if (t == "выключи музыку" or t == "останови музыку" or t == "выключи плеер")
        and not t:find("через", 1, true) then
      pcall(jarvis.audio.stop)
      S.playing = false
      S.paused = false
      S.pos = 0
      S.last_error = ""
      return "Музыка остановлена."
    end
    local music_words = t:find("музык", 1, true) or t:find("трек", 1, true) or t:find("песн", 1, true)
        or t:find("плейлист", 1, true) or t:find("волн", 1, true) or t:find("микс", 1, true)
        or t:find("понрав", 1, true) or t:find("мне нравится", 1, true) or t:find("любим", 1, true)
        or t:find("избранн", 1, true) or t:find("лайк", 1, true) or t:find("homemusic", 1, true)
        or t:find("navidrome", 1, true) or t:find("альбом", 1, true) or t:find("album", 1, true)
        or t:find("исполнитель", 1, true) or t:find("артист", 1, true) or t:find("группа", 1, true)
        or t:find("певец", 1, true) or t:find("певица", 1, true)
        or t:find("радио", 1, true) or t:find("радиостанц", 1, true)
    if not music_words then return nil end
    local tr, err = play_query(text, false)
    if err then return err end
    if tr and tr.Artist ~= "" then
      return "Включаю: " .. tr.Title .. " — " .. tr.Artist .. "."
    end
    return "Включаю: " .. (tr and tr.Title or "трек") .. "."
  end,

  music = function(req)
    return handle_music(req)
  end,

  tools = {
    {
      name = "homemusic_search",
      description = "Ищет треки в домашней библиотеке Navidrome/HomeMusic по названию или исполнителю.",
      parameters = {
        type = "object",
        properties = {
          query = { type = "string", description = "Что искать: название трека или исполнитель" },
          count = { type = "number", description = "Сколько результатов вернуть" },
        },
      },
      handler = function(args)
        local q = ""
        local c = 8
        if type(args) == "table" then
          q = tostring(args.query or "")
          if type(args.count) == "number" then c = math.floor(args.count) end
        end
        return list_tracks(q, c)
      end,
    },
    {
      name = "homemusic_play",
      description = "Включает музыку из HomeMusic/Navidrome: трек по названию, «мою музыку», «моя волна», «микс дня», «понравившиеся», «плейлист <название>».",
      parameters = {
        type = "object",
        properties = {
          query = { type = "string", description = "Название трека/исполнителя, «музыка», «моя волна», «микс дня», «понравившиеся» или «плейлист <название>»" },
        },
        required = { "query" },
      },
      handler = function(args)
        local q = ""
        if type(args) == "table" then q = tostring(args.query or "") end
        return search_and_play(q)
      end,
    },
    {
      name = "homemusic_random",
      description = "Запускает случайный трек из домашней библиотеки Navidrome/HomeMusic.",
      parameters = { type = "object", properties = {} },
      handler = function(args)
        return search_and_play("")
      end,
    },
    {
      name = "homemusic_rate",
      description = "Ставит или убирает лайк/дизлайк текущему треку в HomeMusic. Используй для команд «поставь лайк», «убери лайк», «поставь дизлайк», «убери дизлайк», «не нравится этот трек».",
      parameters = {
        type = "object",
        properties = {
          action = {
            type = "string",
            enum = { "like", "unlike", "dislike", "undislike" },
            description = "like — поставить лайк, unlike — убрать лайк, dislike — поставить дизлайк, undislike — убрать дизлайк",
          },
        },
        required = { "action" },
      },
      handler = function(args)
        local action = type(args) == "table" and tostring(args.action or "like") or "like"
        local id, title, artist = current_track_info()
        if not id then return "Сейчас ничего не играет." end
        local _, err
        if action == "like" then
          if id_in(get_liked_ids(false, 5000), id) then return "Этот трек уже в понравившихся." end
          _, err = set_liked(id, title, artist, true)
        elseif action == "unlike" then
          if not id_in(get_liked_ids(false, 5000), id) then return "Этот трек не в понравившихся." end
          _, err = set_liked(id, title, artist, false)
        elseif action == "dislike" then
          _, err = set_disliked(id, title, artist)
          if not err then S.skip_requested = true; advance_queue() end
        elseif action == "undislike" then _, err = clear_disliked(id)
        else return "Неизвестное действие." end
        if err then return err end
        if action == "like" then return "Лайк поставлен." end
        if action == "unlike" then return "Лайк убран." end
        if action == "dislike" then return "Дизлайк поставлен, переключаю трек." end
        return "Дизлайк убран."
      end,
    },
    {
      name = "homemusic_radio",
      description = "Показывает или включает интернет-радио из Navidrome: список станций, запуск по названию, следующая/предыдущая станция.",
      parameters = {
        type = "object",
        properties = {
          query = { type = "string", description = "Название радиостанции или «список», чтобы показать станции" },
          action = { type = "string", enum = { "list", "play", "next", "prev" }, description = "list — список станций, play — включить станцию, next/prev — переключить станцию" },
        },
      },
      handler = function(args)
        local action = "list"
        local q = ""
        if type(args) == "table" then
          action = tostring(args.action or action)
          q = tostring(args.query or "")
        end
        if action == "list" or q == "список" or q == "станции" then
          return radio_list_text()
        end
        if action == "next" or action == "prev" then
          local r = handle_music({ op = action, args = {} })
          if type(r) == "table" then
            if r.error then return r.error end
            local tr = r.value
            if type(tr) == "table" then return "Включаю радио: " .. tostring(tr.Title or "станцию") .. "." end
            return "Переключаю радиостанцию."
          end
          return "Не удалось переключить радиостанцию."
        end
        local tr, err = play_radio(q ~= "" and q or nil)
        if err then
          if q == "" then return radio_list_text() end
          return err
        end
        return "Включаю радио: " .. tostring(tr and tr.Title or "станцию") .. "."
      end,
    },
  },
}
