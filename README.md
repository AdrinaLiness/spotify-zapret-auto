<div align="center">

# 🐍 spotify-zapret-auto

**Один Python-файл с окном (GUI), который сам держит актуальным [запрет Flowseal](https://github.com/Flowseal/zapret-discord-youtube) и живой IP для Spotify. Обе задачи — полностью автоматически.**

[![Релиз](https://img.shields.io/github/v/release/AdrinaLiness/spotify-zapret-auto?style=for-the-badge&logo=github)](../../releases/latest)
[![Скачиваний](https://img.shields.io/github/downloads/AdrinaLiness/spotify-zapret-auto/total?style=for-the-badge&logo=github)](../../releases)
[![Python](https://img.shields.io/badge/Python-3.8%2B-3776AB?style=for-the-badge&logo=python&logoColor=white)](https://www.python.org/)
[![Платформа](https://img.shields.io/badge/Платформа-Windows-0078D6?style=for-the-badge&logo=windows&logoColor=white)](#)

## ⬇️ Скачать: [последний релиз](../../releases/latest) — файл `spotify_zapret_auto.py`

</div>

---

## ✨ Что делает

1. **ЗАПРЕТ** — следит за релизами Flowseal/zapret-discord-youtube на GitHub (раз в час и при запуске). Вышла новая версия — скачивает её, распаковывает, останавливает запрет, копирует файлы с заменой в папку запрета (ваши `list-general-user.txt`, `my_sites.txt` и настройки не трогаются), дописывает домены Spotify и доп. сайтов (X, TikTok, Rutracker...) в user-список и запускает запрет обратно: была служба — поднимет службу; был батник — найдёт ваш вариант (`general (ALT...).bat`) по аргументам запущенного winws.
2. **SPOTIFY** — Spotify закрыл доступ из РФ, а «рабочие IP» из обсуждений умирают каждые несколько дней. Программа сама берёт свежие IP-кандидаты из репозиториев GitHub (обсуждения #5552/#12444, списки GeoHide, dns.malw.link, Zapret-Manager, публичные DNS), проверяет каждого настоящими HTTPS-запросами ко всем 17 доменам Spotify (вход, API, веб-плеер, обложки), записывает лучший в hosts и по таймеру меняет умерший на живой.
3. **АВТОЗАПУСК** — умеет запускаться вместе с Windows (планировщик задач, права администратора).
4. **ПОДБОР ЛУЧШЕГО ВАРИАНТА** — кнопка «Подобрать лучший батник»: запускает РОДНОЙ тест запрета (тот же, что `service.bat` → Run Tests), он проверяет все general-батники и называет лучший («Best strategy»), программа ставит его службой через родной `service.bat` (1 Install Service → номер варианта).
5. **ПРОВЕРКА ОБНОВЛЕНИЙ ПРОГРАММЫ** — при запуске сверяется с релизами этого репозитория: вышла новая версия — вверху окна появится жёлтая надпись, клик по ней открывает страницу релизов.

## 📥 Установка

- Windows, Python 3.8+ (только стандартная библиотека — ничего ставить не нужно)
- Скачайте `spotify_zapret_auto.py` из [последнего релиза](../../releases/latest) — файл приложен к релизу; исходник также лежит в корне репозитория
- Запуск: `python spotify_zapret_auto.py` (или `pythonw` — без консоли)
- Для записи `hosts` нужны права администратора — при запуске принимайте запрос UAC

## 🖱️ Как пользоваться

| Действие | Что делает |
| --- | --- |
| **Проверить и обновить IP** | полный цикл: собрать кандидатов, проверить, применить лучший |
| **Тест текущего IP** | жив ли IP, который сейчас в hosts |
| **Убрать фикс** | удалить все spotify-строки из hosts |
| **IP вручную** | проверить и применить IP, найденный в обсуждении самостоятельно |
| **Папка…** | указать папку запрета (скрипт ищет сам: рабочий стол, загрузки; пустая папка = установка запрета с нуля) |

Свои сайты — файл `my_sites.txt` рядом со скриптом: один домен на строку без `https://`; строка `-домен` убирает домен из встроенного списка; `#` — комментарий.

## ⚠️ Важно

- Если включён VPN, проверка IP идёт через туннель и может соврать — отключайте VPN на время проверки.
- Ни один IP не прошёл проверку? В источниках пока нет живых — автопроверка повторит поиск, или посмотрите обсуждение [#5552](https://github.com/Flowseal/zapret-discord-youtube/discussions/5552).
- Обход использует чужие прокси-серверы (как и любой hosts-фикс из обсуждений). Не входите в них в важные аккаунты через Spotify, музыку слушать — можно.

## 📁 Структура репозитория

| Файл / папка | Что это |
| --- | --- |
| `spotify_zapret_auto.py` | вся программа (v2.0, GUI, один файл) |
| `my_sites.txt` | список ваших доп. доменов |
| `v1.x/` | PowerShell-пакет легаси-версий 1.0–1.7 |

## 📜 История версий

- **2.0** — переписано на Python: один файл с окном вместо пакета PowerShell-скриптов 1.x; добавлена проверка собственных обновлений с GitHub. [Сравнение с 1.7](../../compare/1.7...2.0)
- **1.0–1.7** — PowerShell-пакет (`install_zapret.bat`, `update_zapret.ps1` и т.д.) — см. [старые релизы](../../releases) и папку [`v1.x/`](v1.x/).

## 🙏 Благодарности

- [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube) — сам запрет
- [inihan36-tech/spotify-ip-search](https://github.com/inihan36-tech/spotify-ip-search) — идея проверки IP-кандидатов
- Обсуждения [#5552](https://github.com/Flowseal/zapret-discord-youtube/discussions/5552) и [#12444](https://github.com/Flowseal/zapret-discord-youtube/discussions/12444)
