# spotify-zapret-auto

Автоматизация для Windows на базе [zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube):

1. **Автообновление запрета** — при каждом входе в Windows проверяет последний релиз Flowseal, скачивает и распаковывает с заменой (твои настройки остаются), перезапускает запрет как был (служба или самый подходящий bat-ник — сам определяет стратегию).
2. **Фикс Spotify** — автоматически подбирает живой IP-фронт (источник: [GeoHideDNS](https://github.com/Internet-Helper/GeoHideDNS), проверка TCP:443) и прописывает его в `hosts` для 21 домена Spotify + добавляет домены обложек в `list-general-user.txt` (иначе альбомы/синглы без картинок).
3. **Доп. сайты** — дописывает в `lists\list-general-user.txt` домены сайтов, которых нет в дефолтных списках запрета, но которые работают через него: **X (Twitter), Instagram, Facebook, WhatsApp, Threads, Reddit, LinkedIn, ChatGPT/OpenAI**. Список редактируется.

## Быстрый старт

1. Скачай `spotify_zapret_auto.zip` со страницы [Releases](../../releases) (или Code → Download ZIP).
2. Распакуй в любую папку.
3. Двойной клик **`install_auto_update.bat`** (сам запросит права администратора) — он скопирует скрипты в папку запрета (`_spotify_auto`) и создаст задачу планировщика на вход в Windows, затем сразу выполнит первый прогон.
4. Чтобы обновить запрет до последней версии прямо сейчас — один раз запусти **`force_update.bat`**.

Папка запрета по умолчанию: `C:\Users\Admin\Desktop\Discord` (если у тебя иначе — переименуй папку или держи её в `%USERPROFILE%\Desktop\Discord`).

## Что происходит при каждом входе в Windows

Задача `SpotifyZapretAutoUpdate` (silent) запускает оба скрипта:

1. **Zapret**: узнаёт последний релиз (`releases/latest`, API + запасной способ через редирект). Если версия новее сохранённой — **сначала скачивает и распаковывает zip во временную папку (запрет всё ещё работает)**, потом останавливает службу `zapret` / `winws.exe` (иначе Windows не даст заменить файлы запущенного запрета), копирует файлы с заменой (`robocopy /E` — ничего лишнего не удаляет) и запускает запрет обратно. Первый запуск только сохраняет текущую версию. GitHub недоступен — ничего не ломается.
2. **Spotify hosts**: качает свежий список IP (GeoHideDNS eu / зеркало jsDelivr), проверяет TCP:443, делает бэкап `hosts`, стирает старые spotify-строки и свой старый блок, пишет 21 проверенный домен на живой IP, чистит DNS-кэш. Ни один IP не жив — hosts не трогается.
3. **Список запрета**: дописывает домены Spotify (обложки) и доп. сайты из `my_sites.txt` в `lists\list-general-user.txt`.

## Как zapret запускается после обновления

- **Была служба `zapret`** → служба запускается снова (она сама поднимет winws с записанной стратегией).
- **Был winws.exe, запущенный bat-ником** → сначала стандартный тест zapret-а `service.bat status_zapret` (ровно то, что вызывают все варианты батников перед стартом), затем скрипт **сам находит и запускает самый подходящий bat-ник**: стратегия определяется по прежним аргументам winws (сравнение сигнатур `--dpi-desync`-параметров и `.bin`-фейков между сохранённой командной строкой и содержимым всех `general*.bat`). Bat не найден — winws поднимается с прежними аргументами напрямую.
- **Запрет не был запущен** → ничего не стартует сам.

## Доп. сайты (X, Instagram, ...)

В дефолтных списках Flowseal этих сайтов нет, но если дописать их домены в `list-general-user.txt` — zapret обходит DPI и они открываются. Скрипт делает это автоматически.

Домены живут в `lists\list-general-user.txt` — это официальный пользовательский список zapret-а: его читают **все** варианты bat-ников и служба (`--hostlist`), и его **нет в релизе**, поэтому обновление запрета его не затирает (в отличие от `list-general.txt`, который перезаписывается каждым обновлением).

Свой список: после установки открой `C:\Users\Admin\Desktop\Discord\_spotify_auto\my_sites.txt` блокнотом:

- один домен на строку, без `https://` (просто `x.com`);
- строки с `#` — комментарии;
- файл **полностью заменяет** встроенный список (можно и убрать лишнее, и добавить своё — например `meduza.io`);
- после правки перезапусти запрет (свой general-вариант) или запусти `run_update.bat`.

Встроенный список по умолчанию:

```
x.com, twitter.com, twimg.com, t.co, twttr.com,
instagram.com, cdninstagram.com, fbcdn.net,
facebook.com, fb.com, threads.net,
whatsapp.com, whatsapp.net,
reddit.com, redditstatic.com, redd.it, redditmedia.com,
linkedin.com, licdn.com,
openai.com, chatgpt.com, oaistatic.com, oaiusercontent.com
```

> Честно: работает не каждый сайт и не с каждым вариантом запрета — зависит от провайдера. Если сайт не открылся — перезапусти запрет другим general-вариантом и проверь, что все нужные домены есть в `my_sites.txt` (для X картинки/видео грузятся с `twimg.com`).

## Файлы пакета

| Файл | Назначение |
| --- | --- |
| `install_auto_update.bat` | Установить (один раз): копирует скрипты в `_spotify_auto`, создаёт задачу планировщика, делает первый прогон |
| `run_update.bat` | Проверить/обновить прямо сейчас (сам поднимает права) |
| `force_update.bat` | Принудительно скачать последний релиз запрета |
| `update_zapret.ps1` | Логика автообновления запрета + перезапуск (запускается bat-ами) |
| `update_spotify_hosts.ps1` | Логика hosts + list-general-user (запускается bat-ами) |
| `my_sites.txt` | Твой список доп. сайтов (редактируется блокнотом) |
| `remove_auto_update.bat` | Отключить автозапуск |
| `README.txt` | Та же документация текстом (для блокнота) |

## Про обложки Spotify (почему не грузились)

1. Фронт-IP из hosts обслуживает только основные домены — картинки (`*.spotifycdn.com`, часть `*.scdn.co`) он не отдаёт, они должны идти через zapret, поэтому домены прописаны в `list-general-user.txt`.
2. После правки списка zapret нужно перезапустить (он читает список только на старте).

## Лог и откат

- Лог: `%ProgramData%\SpotifyZapretAuto\zapret_update.log`, там же `zapret_version.txt`.
- Автозапуск: `remove_auto_update.bat`.
- hosts: удали блок между `# === SPOTIFY-FIX-BEGIN (auto) ===` / `# === SPOTIFY-FIX-END (auto) ===` или восстанови `hosts.spotify-backup-*` (лежит рядом с hosts).
- list-general-user.txt: удали строки после пометки `# --- added by spotify_zapret_auto ...` и очисти `my_sites.txt`.

## Источники

- IP: [Internet-Helper/GeoHideDNS](https://github.com/Internet-Helper/GeoHideDNS) (`hosts/eu/hosts`)
- Обсуждение: [Flowseal/zapret-discord-youtube#1136](https://github.com/Flowseal/zapret-discord-youtube/issues/1136)
- Релизы запрета: [Flowseal/zapret-discord-youtube/releases](https://github.com/Flowseal/zapret-discord-youtube/releases)

## Версии пакета

- **v4.1** — после обновления запрет запускается сам: стандартный тест `service.bat status_zapret` + автоматический подбор самого подходящего bat-ника по прежней стратегии winws (или перезапуск службы); скачивание до остановки запрета (меньше простоя); домены переехали в `list-general-user.txt` — официальный user-список, который читают все bat-ники и служба и который не затирается обновлением.
- **v4** — доп. сайты в списке запрета (X, Instagram, Facebook, Reddit, LinkedIn, ChatGPT), редактируемый `my_sites.txt`.
- **v3** — автообновление запрета с GitHub, точный путь к папке запрета, явные домены фикса обложек.
- **v2** — фикс обложек: мёртвые записи убраны из hosts, проверенные image-домены добавлены, автопатч списка запрета.
- **v1** — первая версия (19 доменов в hosts).
