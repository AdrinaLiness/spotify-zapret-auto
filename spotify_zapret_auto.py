#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Spotify Zapret Auto — автообновление запрета (Flowseal) + рабочий IP для Spotify.

Две задачи, обе автоматические:
  1) ЗАПРЕТ: сам следит за релизами Flowseal/zapret-discord-youtube на GitHub.
     Вышла новая версия — скачивает её, распаковывает, останавливает запрет,
     копирует файлы С ЗАМЕНОЙ в папку запрета (ваши list-general-user.txt,
     my_sites.txt и настройки не трогаются), дописывает домены Spotify и
     доп. сайтов (X, TikTok, Rutracker...) в user-список и запускает запрет
     обратно: была служба — поднимет службу; был батник — найдёт ваш вариант
     (general (ALT...).bat) по аргументам запущенного winws.
  2) SPOTIFY: Spotify закрыл доступ из РФ, а «рабочие IP» из обсуждений умирают
     каждые несколько дней. Инструмент сам берёт свежие IP-кандидаты из
     репозиториев GitHub (обсуждения #5552/#12444, списки GeoHide,
     dns.malw.link, Zapret-Manager, публичные DNS), проверяет каждого
     настоящими HTTPS-запросами ко всем доменам Spotify, записывает лучший
     в hosts и по таймеру меняет умерший на живой.
  3) Умеет запускаться вместе с Windows (планировщик, права администратора).
  4) ПОДБОР ЛУЧШЕГО ВАРИАНТА (кнопка «Подобрать лучший батник»): сама
     запускает РОДНОЙ тест запрета (тот же, что service.bat -> Run Tests),
     он по очереди проверяет все general-батники и называет лучший
     («Best strategy»); программа ставит его службой через РОДНОЙ
     service.bat (1 Install Service -> номер варианта).

Запуск:  python spotify_zapret_auto.py     (или pythonw — без консоли)
Идея проверок взята из проекта inihan36-tech/spotify-ip-search,
обсуждения: https://github.com/Flowseal/zapret-discord-youtube/discussions/5552
"""

import ctypes
import ipaddress
import json
import os
import re
import shutil
import socket
import ssl
import struct
import subprocess
import sys
import tempfile
import threading
import time
import zipfile
from concurrent.futures import ThreadPoolExecutor
from html import unescape
from pathlib import Path
from urllib.parse import urljoin, urlencode, urlsplit, unquote
from urllib import request as urlreq

import tkinter as tk
from tkinter import scrolledtext, ttk

# ----------------------------------------------------------------------------
# Константы
# ----------------------------------------------------------------------------

APP_NAME = "Spotify Zapret Auto"
TOOL_VERSION = "2.0"
SCRIPT_PATH = Path(__file__).resolve()
SETTINGS_PATH = SCRIPT_PATH.with_name("spotizap_settings.json")

UA = ("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/124.0 Safari/537.36")

# --- источники IP (все «из репозиториев», не из локального файла) ------------
DISCUSSIONS = {
    "обсуждение #5552": "https://github.com/Flowseal/zapret-discord-youtube/discussions/5552",
    "обсуждение #12444": "https://github.com/Flowseal/zapret-discord-youtube/discussions/12444",
}
HOST_LISTS = {
    "GeoHide EU": "https://raw.githubusercontent.com/Internet-Helper/GeoHideDNS/main/hosts/eu/hosts",
    "GeoHide RU": "https://raw.githubusercontent.com/Internet-Helper/GeoHideDNS/main/hosts/hosts",
    "GeoHide US": "https://raw.githubusercontent.com/Internet-Helper/GeoHideDNS/main/hosts/us/hosts",
    "dns.malw.link": "https://raw.githubusercontent.com/ImMALWARE/dns.malw.link/master/hosts",
    "Zapret-Manager EU": "https://raw.githubusercontent.com/StressOzz/Zapret-Manager/main/files/GeoHide_hosts_EU",
    "Zapret-Manager RU": "https://raw.githubusercontent.com/StressOzz/Zapret-Manager/main/files/GeoHide_hosts_RU",
    "Zapret-Manager US": "https://raw.githubusercontent.com/StressOzz/Zapret-Manager/main/files/GeoHide_hosts_US",
    "Zapret-Manager malw": "https://raw.githubusercontent.com/StressOzz/Zapret-Manager/main/files/hosts_malw.link.txt",
}
SMART_DNS_HOST = "dns.malw.link"
SMART_DNS_SERVERS = ("179.254.166.171", "164.5.224.81")
DOH_RESOLVERS = {
    "Google DNS": ("dns.google", "8.8.8.8"),
    "Cloudflare DNS": ("cloudflare-dns.com", "1.1.1.1"),
}
# исходный проект-вдохновитель: проверка его новых версий
REF_LATEST_URL = "https://github.com/inihan36-tech/spotify-ip-search/releases/latest"
REF_KNOWN_VERSION = "1.1.3"

# --- запрет Flowseal: автообновление ------------------------------------------
ZAPRET_API_LATEST = ("https://api.github.com/repos/Flowseal/zapret-discord-youtube"
                     "/releases/latest")
ZAPRET_LATEST_PAGE = ("https://github.com/Flowseal/zapret-discord-youtube"
                      "/releases/latest")
ZAPRET_ASSET_URL = ("https://github.com/Flowseal/zapret-discord-youtube/releases/"
                    "download/{tag}/zapret-discord-youtube-{tag}.zip")
ZAPRET_ZIPBALL_URL = ("https://github.com/Flowseal/zapret-discord-youtube/archive/"
                      "{tag}.zip")
ZAPRET_SERVICE = "zapret"          # имя службы у service.bat Flowseal
ZAPRET_PROC_NAMES = ("winws.exe", "winws2.exe")
ZAPRET_CHECK_PERIOD = 3600         # проверять релизы запрета раз в час
ZAPRET_MATCH_MIN = 0.6             # порог сходства для выбора батника
ZAPRET_TEST_WAIT_MIN = 45          # сколько минут ждать родной тест конфигов
ZAPRET_SVC_WAIT_SEC = 180          # сколько секунд ждать установку службы

# --- домены для user-списка запрета (lists\list-general-user.txt) -------------
SPOTIFY_LIST_DOMAINS = ("scdn.co", "spotifycdn.com")   # обложки альбомов/синглов
EXTRA_SITE_DOMAINS = (
    "x.com", "twitter.com", "twimg.com",                       # X / Twitter
    "instagram.com", "cdninstagram.com",                       # Instagram
    "facebook.com", "fbcdn.net",                               # Facebook
    "reddit.com", "redditstatic.com", "redd.it",               # Reddit
    "linkedin.com",                                             # LinkedIn
    "chatgpt.com", "openai.com", "oaistatic.com",              # ChatGPT
    "tiktok.com", "tiktokv.com", "tiktokcdn.com", "tiktokvideo.com",
    "rutracker.org", "rutracker.net", "rutracker.cc", "t-ru.org", "maintracker.org",
    "grok.com", "x.ai",                                        # Grok
    "soundcloud.com", "sndcdn.com", "soundcloud.cloud",        # SoundCloud
)
MY_SITES_PATH = SCRIPT_PATH.with_name("my_sites.txt")
MY_SITES_TEMPLATE = """\
# Дополнительные сайты для списка запрета (list-general-user.txt).
# Правила:
#   один домен на строку, без https:// — например:  x.com
#   строка -домен (с минусом) убирает домен из встроенного списка:  -instagram.com
#   строки с # — комментарии.
# Домены Spotify (обложки) добавляются всегда. Список применится после
# перезапуска запрета (или кнопкой «Обновить запрет»).
"""

# --- домены Spotify: 17 целей проверки (как в spotify-ip-search) -------------
TARGETS = {
    "spotify.com": "/",
    "www.spotify.com": "/",
    "api.spotify.com": "/v1/me",
    "login5.spotify.com": "/",
    "encore.scdn.co": "/",
    "gew1-spclient.spotify.com": "/metadata/4/track/3n3Ppam7vgaVa1iaRUc9Lp",
    "spclient.wg.spotify.com": "/metadata/4/track/3n3Ppam7vgaVa1iaRUc9Lp",
    "api-partner.spotify.com": "/pathfinder/v1/query",
    "aet.spotify.com": "/",
    "accounts.spotify.com": "/login",
    "open.spotify.com": "/",
    "accounts.scdn.co": "/",
    "gew1-dealer.spotify.com": "/",
    "www-growth.scdn.co": "/",
    "scdn.co": "/",
    "www.scdn.co": "/",
    "i.scdn.co": "/image/ab67616d00001e02ff9ca10b55ce82ae553c8228",
}
CORE_DOMAINS = ("open.spotify.com", "accounts.spotify.com",
                "api.spotify.com", "spclient.wg.spotify.com")
DISCOVERY_DOMAINS = CORE_DOMAINS + ("i.scdn.co",)
CDN_ROOTS = {"encore.scdn.co", "accounts.scdn.co", "www-growth.scdn.co",
             "scdn.co", "www.scdn.co"}
MIN_APPLY_DOMAINS = 9      # минимум пройденных доменов, чтобы применить IP
PROBE_TIMEOUT = 4          # секунд на одну HTTPS-проверку
MAX_CANDIDATES = 36        # больше столько кандидатов не проверяем

# запасной список (если GitHub вообще не открывается); собран 29.11.2026
# из обсуждения #5552 и открытых списков
FALLBACK_IPS = (
    "45.198.0.84", "185.4.64.180", "48.102.233.174", "217.60.179.6",
    "31.58.216.201", "37.221.93.128", "37.221.93.141", "5.175.161.3",
    "5.175.161.40", "45.13.237.213", "143.20.64.192", "31.25.239.132",
    "193.233.112.67", "159.194.200.33", "193.233.112.68", "193.233.112.88",
    "192.255.159.240", "192.255.159.241", "107.175.76.134", "192.3.233.253",
    "143.20.64.55", "217.60.245.219", "217.60.245.233", "2.27.118.34",
    "103.27.157.38", "45.155.204.190", "37.230.192.51", "77.239.114.0",
    "95.182.120.241", "204.12.192.222", "134.0.118.88", "185.246.223.127",
    "185.87.51.182", "142.54.189.109", "63.141.252.206", "46.8.158.6",
)

# --- тема GitHub Dark ---------------------------------------------------------
BG = "#0d1117"
PANEL = "#161b22"
BORDER = "#30363d"
FG = "#e6edf3"
MUTED = "#8b949e"
GREEN = "#238636"
GREEN_HOVER = "#2ea043"
SPOTIFY = "#1db954"
RED = "#f85149"
YELLOW = "#d29922"
BLUE = "#58a6ff"
INPUT = "#010409"
BTN2 = "#21262d"
BTN2_HOVER = "#30363d"
FONT = ("Segoe UI", 10)
FONT_BOLD = ("Segoe UI", 10, "bold")
FONT_TITLE = ("Segoe UI", 13, "bold")
FONT_MONO = ("Consolas", 9)

INTERVALS = (15, 30, 60, 120)

# ----------------------------------------------------------------------------
# Сеть: общие помощники
# ----------------------------------------------------------------------------

def public_ipv4(value):
    """IPv4 публичный и валидный, иначе None."""
    try:
        addr = ipaddress.IPv4Address(value)
    except ValueError:
        return None
    if addr.is_global and not addr.is_multicast:
        return str(addr)
    return None


def http_fetch(url, timeout=15, accept=None, max_bytes=8_000_000):
    """GET через urllib. Бросает исключение при ошибке."""
    req = urlreq.Request(url, headers={"User-Agent": UA})
    if accept:
        req.add_header("Accept", accept)
    with urlreq.urlopen(req, timeout=timeout) as resp:
        return resp.read(max_bytes)


def https_via_ip(domain, path, ip, timeout=5, max_bytes=200_000,
                 accept="*/*"):
    """HTTPS-запрос к конкретному IP с SNI/Host = domain. Возвращает тело."""
    ctx = ssl.create_default_context()
    with socket.create_connection((ip, 443), timeout=timeout) as raw:
        raw.settimeout(timeout)
        with ctx.wrap_socket(raw, server_hostname=domain) as tls:
            tls.settimeout(timeout)
            tls.sendall(("GET {} HTTP/1.1\r\nHost: {}\r\nUser-Agent: {}\r\n"
                         "Accept: {}\r\nConnection: close\r\n\r\n"
                         .format(path, domain, UA, accept)).encode("ascii"))
            data = b""
            while len(data) < max_bytes:
                try:
                    part = tls.recv(16384)
                except socket.timeout:
                    break
                if not part:
                    break
                data += part
    head, _, body = data.partition(b"\r\n\r\n")
    return body


def errname(exc):
    """Короткое имя сетевой ошибки для журнала."""
    names = {
        "TimeoutError": "таймаут", "socket.timeout": "таймаут",
        "ConnectionRefusedError": "отказ соединения",
        "ConnectionResetError": "сброс соединения",
        "ConnectionAbortedError": "обрыв соединения",
        "SSLEOFError": "TLS сброшен",
        "SSLZeroReturnError": "TLS закрыт",
        "SSLCertVerificationError": "сертификат не совпал",
        "OSError": "недоступен",
    }
    for cls in type(exc).__mro__:
        if cls.__name__ in names:
            return names[cls.__name__]
    return type(exc).__name__


# ----------------------------------------------------------------------------
# Проверка одного IP на доменах Spotify
# ----------------------------------------------------------------------------

def expected_response(domain, code, headers, body, redirect=""):
    """Ожидаемый «правильный» ответ Spotify для домена (как в spotify-ip-search)."""
    ct = headers.get("content-type", "")
    auth = headers.get("www-authenticate", "")
    if domain == "api.spotify.com":
        return code == 401 and b"access token" in body.lower()
    if domain in ("spclient.wg.spotify.com", "gew1-spclient.spotify.com",
                  "api-partner.spotify.com"):
        return code == 401 and 'realm="spotify"' in auth.lower()
    if domain == "i.scdn.co":
        return code == 200 and ct.lower().startswith("image/") and bool(body)
    if domain in ("login5.spotify.com", "aet.spotify.com"):
        return code == 404 and not body.strip()
    if domain == "gew1-dealer.spotify.com":
        return code == 401 and body.strip() == b"401 Unauthorized"
    if domain in CDN_ROOTS:
        return ((code == 200 and bool(body)) or
                (code == 403 and (b"access denied" in body.lower() or
                                  b"forbidden" in body.lower())))
    if domain in ("spotify.com", "www.spotify.com") and code in (301, 302, 303, 307, 308):
        target = "www.spotify.com" if domain == "spotify.com" else "open.spotify.com"
        dest = urlsplit(redirect)
        return dest.scheme == "https" and dest.netloc.lower() == target
    return code == 200 and b"<html" in body.lower() and b"spotify" in body.lower()


def probe(domain, ip, timeout=PROBE_TIMEOUT):
    """Проверка IP на домене: TLS + HTTP. Возвращает (ok, причина, секунды)."""
    started = time.time()
    path = TARGETS[domain]
    for _ in range(3):
        try:
            ctx = ssl.create_default_context()
            with socket.create_connection((ip, 443), timeout=timeout) as raw:
                raw.settimeout(timeout)
                with ctx.wrap_socket(raw, server_hostname=domain) as tls:
                    tls.settimeout(timeout)
                    tls.sendall(("GET {} HTTP/1.1\r\nHost: {}\r\nUser-Agent: {}\r\n"
                                 "Accept: */*\r\nConnection: close\r\n\r\n"
                                 .format(path, domain, UA)).encode("ascii"))
                    data = b""
                    while len(data) < 60_000:
                        try:
                            part = tls.recv(8192)
                        except socket.timeout:
                            break
                        if not part:
                            break
                        data += part
        except (OSError, ssl.SSLError) as exc:
            return False, errname(exc), time.time() - started
        head, _, body = data.partition(b"\r\n\r\n")
        lines = head.split(b"\r\n")
        if not lines or b" " not in lines[0]:
            return False, "нет HTTP-ответа", time.time() - started
        try:
            code = int(lines[0].split(b" ", 2)[1])
        except (IndexError, ValueError):
            return False, "кривой HTTP-ответ", time.time() - started
        headers = {}
        for line in lines[1:]:
            key, _, val = line.partition(b":")
            if key:
                headers[key.strip().lower().decode("latin-1")] = val.strip().decode("latin-1")
        if code in (301, 302, 303, 307, 308) and headers.get("location"):
            location = headers["location"]
            dest = urlsplit(urljoin("https://" + domain + path, location))
            if dest.scheme == "https" and dest.netloc.lower() == domain:
                # редирект внутри того же домена — идём за ним
                path = dest.path or "/"
                if dest.query:
                    path += "?" + dest.query
                continue
            ok = expected_response(domain, code, headers, body, location)
            return ok, "HTTP {}".format(code), time.time() - started
        ok = expected_response(domain, code, headers, body)
        return ok, "HTTP {}".format(code), time.time() - started
    return False, "слишком много редиректов", time.time() - started


def tcp_alive(ip, timeout=1.5):
    try:
        with socket.create_connection((ip, 443), timeout=timeout):
            return True
    except OSError:
        return False


def check_candidate(ip):
    """Поэтапная проверка кандидата: TCP -> 4 основных домена -> все 17.
    Возвращает (ip, core_ok, full_ok, avg_ms, passed_domains)."""
    if not tcp_alive(ip):
        return ip, 0, 0, 0.0, set()
    core_ok, core_ms = 0, []
    for domain in CORE_DOMAINS:
        ok, why, secs = probe(domain, ip)
        core_ok += ok
        if ok:
            core_ms.append(secs)
    if core_ok < 3:
        return ip, core_ok, 0, 0.0, set()
    passed, total_ms = set(), 0.0
    for domain in TARGETS:
        ok, why, secs = probe(domain, ip)
        if ok:
            passed.add(domain)
            total_ms += secs
    avg = (total_ms / len(passed) * 1000) if passed else 0.0
    return ip, core_ok, len(passed), avg, passed


def check_manual_ip(ip):
    """Полная проверка одного IP на всех доменах без поэтапности."""
    passed, total_ms = set(), 0.0
    for domain in TARGETS:
        ok, why, secs = probe(domain, ip)
        if ok:
            passed.add(domain)
            total_ms += secs
    avg = (total_ms / len(passed) * 1000) if passed else 0.0
    return len(passed), avg, passed


# ----------------------------------------------------------------------------
# DNS-источники: SmartDNS (DoT), DoH, системный DNS
# ----------------------------------------------------------------------------

def _skip_dns_name(message, offset):
    while message[offset]:
        length = message[offset]
        if length & 0xC0 == 0xC0:
            return offset + 2
        offset += 1 + length
    return offset + 1


def smart_dns_lookup(domain):
    """DNS-over-TLS запрос к SmartDNS dns.malw.link (возвращает рабочие для РФ IP)."""
    question = b"".join(bytes((len(label),)) + label.encode("ascii")
                        for label in domain.split("."))
    query = struct.pack("!6H", 0x5350, 0x0100, 1, 0, 0, 0) + question + b"\x00\x00\x01\x00\x01"
    ctx = ssl.create_default_context()
    for server in SMART_DNS_SERVERS:
        try:
            with socket.create_connection((server, 853), timeout=4) as raw:
                with ctx.wrap_socket(raw, server_hostname=SMART_DNS_HOST) as tls:
                    tls.sendall(struct.pack("!H", len(query)) + query)
                    with tls.makefile("rb") as stream:
                        size, = struct.unpack("!H", stream.read(2))
                        reply = stream.read(size)
            _, flags, _, answers, _, _ = struct.unpack_from("!6H", reply)
            if not flags & 0x8000:
                continue
            offset = _skip_dns_name(reply, 12) + 4
            records = set()
            for _ in range(answers):
                offset = _skip_dns_name(reply, offset)
                kind, rclass, _, length = struct.unpack_from("!HHIH", reply, offset)
                offset += 10
                data = reply[offset:offset + length]
                if kind == 1 and rclass == 1 and length == 4:
                    addr = public_ipv4(".".join(map(str, data)))
                    if addr:
                        records.add(addr)
                offset += length
            if records:
                return records
        except (OSError, struct.error, IndexError, ValueError):
            continue
    return set()


def doh_lookup(domain):
    """DNS-over-HTTPS через Google/Cloudflare (подключение по закреплённому IP)."""
    for label, (host, ip) in DOH_RESOLVERS.items():
        for scheme_path in ("/resolve", "/dns-query"):
            try:
                path = scheme_path + "?" + urlencode({"name": domain, "type": "A"})
                body = https_via_ip(host, path, ip, timeout=5, max_bytes=64_000,
                                    accept="application/dns-json")
                answer = json.loads(body)
                if answer.get("Status") != 0:
                    continue
                addrs = {rec.get("data") for rec in answer.get("Answer", [])
                         if rec.get("type") == 1}
                addrs = {a for a in addrs if public_ipv4(a)}
                if addrs:
                    return addrs
            except Exception:
                continue
    return set()


def system_dns_lookup(domain):
    try:
        records = socket.getaddrinfo(domain, 443, socket.AF_INET, socket.SOCK_STREAM)
    except OSError:
        return set()
    return {public_ipv4(r[4][0]) for r in records if public_ipv4(r[4][0])}


# ----------------------------------------------------------------------------
# Парсинг источников: обсуждения GitHub и списки hosts
# ----------------------------------------------------------------------------

def discussion_ips(page):
    """IP из текста страницы обсуждения, более новые — раньше."""
    page = re.sub(r"<(script|style)\b[^>]*>.*?</\1\s*>", " ", page, flags=re.I | re.S)
    page = unescape(re.sub(r"<[^>]+>", " ", page))
    pattern = (r"(?<![\w.])((?:\d{1,3}\.){3}\d{1,3})\s+"
               r"(?:[a-z0-9-]+\.)*(?:spotify\.com|spotifycdn\.(?:com|net)|scdn\.co)\b(?!\.)")
    matches = re.findall(pattern, page, flags=re.I)
    out = []
    for ip in reversed(matches):          # в HTML новые комментарии ниже
        if ip not in out:
            out.append(ip)
    return [ip for ip in out if public_ipv4(ip)]


def host_list_ips(text):
    """IP из файла hosts-формата (репозиториев GeoHide / malw / Zapret-Manager)."""
    counts = {}
    for line in text.splitlines():
        fields = line.partition("#")[0].split()
        if len(fields) < 2:
            continue
        ip = public_ipv4(fields[0])
        if not ip:
            continue
        domains = {name.rstrip(".").lower() for name in fields[1:]} & set(TARGETS)
        if domains:
            counts.setdefault(ip, set()).update(domains)
    return [ip for ip, _ in sorted(counts.items(), key=lambda kv: -len(kv[1]))]


def gather_candidates(log_fn):
    """Собирает кандидатов из всех источников. Возвращает [(ip, источник)]."""
    found = {}

    def add(ips, label):
        fresh = 0
        for ip in ips:
            if ip and ip not in found:
                found[ip] = label
                fresh += 1
        if fresh:
            log_fn("{}: +{} IP".format(label, fresh))
        return fresh

    # 1) обсуждения GitHub (самые свежие IP — люди постят каждый день)
    for label, url in DISCUSSIONS.items():
        try:
            page = http_fetch(url, timeout=20).decode("utf-8", "replace")
            add(discussion_ips(page), label)
        except Exception as exc:
            log_fn("{} недоступен ({})".format(label, errname(exc)))

    # 2) списки hosts из репозиториев
    for label, url in HOST_LISTS.items():
        try:
            text = http_fetch(url, timeout=15).decode("utf-8-sig", "replace")
            add(host_list_ips(text), label)
        except Exception as exc:
            log_fn("{} недоступен ({})".format(label, errname(exc)))

    # 3) SmartDNS dns.malw.link (DNS-over-TLS) — рабочие IP для РФ
    smart = set()
    for domain in DISCOVERY_DOMAINS:
        smart |= smart_dns_lookup(domain)
    add(sorted(smart), "SmartDNS " + SMART_DNS_HOST)

    # 4) системный DNS
    system = set()
    for domain in DISCOVERY_DOMAINS:
        system |= system_dns_lookup(domain)
    add(sorted(system), "системный DNS")

    # 5) DoH Google/Cloudflare
    doh = set()
    for domain in DISCOVERY_DOMAINS:
        doh |= doh_lookup(domain)
    add(sorted(doh), "DoH")

    if not found:
        add(FALLBACK_IPS, "встроенный запасной список")

    ordered = list(found.items())[:MAX_CANDIDATES]
    return ordered


# ----------------------------------------------------------------------------
# Работа с файлом hosts
# ----------------------------------------------------------------------------

def hosts_path():
    override = os.environ.get("SPOTIZAP_HOSTS")
    if override:
        return Path(override)
    if os.name == "nt":
        root = os.environ.get("SystemRoot", r"C:\Windows")
        return Path(root) / "System32" / "drivers" / "etc" / "hosts"
    return Path("/etc/hosts")


def is_spotify_name(name):
    n = name.rstrip(".").lower()
    if n in ("spotify.com", "scdn.co"):
        return True
    return n.endswith((".spotify.com", ".scdn.co", ".spotifycdn.com", ".spotifycdn.net"))


def strip_spotify(content_bytes):
    """Убирает все spotify-строки (и spotify-алиасы из смешанных строк)."""
    bom = b"\xef\xbb\xbf" if content_bytes.startswith(b"\xef\xbb\xbf") else b""
    content = content_bytes[len(bom):]
    newline = b"\r\n" if (b"\r\n" in content or b"\n" not in content) else b"\n"
    lines = []
    for body in content.splitlines():
        fields, separator, comment = body.partition(b"#")
        columns = fields.split()
        if len(columns) < 2:
            if not columns and comment:
                # убираем старые метки этого инструмента
                if comment.strip().lower().startswith(b"spotify zapret auto"):
                    continue
            lines.append(body + newline)
            continue
        aliases = columns[1:]
        kept = [a for a in aliases
                if not is_spotify_name(a.decode("latin-1", "replace"))]
        if len(kept) == len(aliases):
            lines.append(body + newline)
        elif kept:
            suffix = b" " + separator + comment if separator else b""
            lines.append(b" ".join([columns[0]] + kept) + suffix + newline)
        elif separator:
            lines.append(separator + comment + newline)
    result = b"".join(lines)
    return bom, newline, result


def build_hosts_content(original, ip, domains):
    """Файл hosts после применения ip: старые spotify-строки убраны, новые добавлены."""
    bom, newline, base = strip_spotify(original)
    if base and not base.endswith(newline):
        base += newline
    stamp = time.strftime("%d.%m.%Y")
    header = (b"# spotify zapret auto " + stamp.encode("ascii") +
              b" (source: github discussions)" + newline)
    records = b"".join(ip.encode("ascii") + b" " +
                       domain.encode("ascii") + newline for domain in domains)
    return bom + base + header + records


def read_hosts():
    path = hosts_path()
    if not path.is_file():
        return b""
    return path.read_bytes()


def write_hosts(new_bytes):
    path = hosts_path()
    backup = path.with_name("hosts.spotizap.bak")
    try:
        if path.is_file():
            backup.write_bytes(path.read_bytes())
    except OSError:
        pass
    tmp = path.with_name("hosts.spotizap.tmp")
    tmp.write_bytes(new_bytes)
    try:
        os.replace(str(tmp), str(path))
    except OSError:
        path.write_bytes(new_bytes)
        try:
            tmp.unlink()
        except OSError:
            pass


def apply_ip_to_hosts(ip, domains):
    """Записывает IP в hosts (перед этим чистит старые spotify-строки)."""
    ordered = [d for d in TARGETS if d in domains]
    if len(ordered) < MIN_APPLY_DOMAINS:
        raise RuntimeError("слишком мало доменов прошло проверку "
                           "({}/{})".format(len(ordered), MIN_APPLY_DOMAINS))
    original = read_hosts()
    new_bytes = build_hosts_content(original, ip, ordered)
    if new_bytes == original:
        return False
    write_hosts(new_bytes)
    return True


def remove_fix_from_hosts():
    """Удаляет все spotify-строки из hosts (полный откат фикса)."""
    original = read_hosts()
    bom, newline, base = strip_spotify(original)
    if bom + base == original:
        return False
    write_hosts(bom + base)
    return True


def current_hosts_ip():
    """IP из первой spotify-строки hosts (или None)."""
    content = read_hosts()
    for line in content.splitlines():
        fields = line.decode("utf-8", "replace").partition("#")[0].split()
        if len(fields) >= 2 and public_ipv4(fields[0]):
            if any(is_spotify_name(name) for name in fields[1:]):
                return fields[0]
    return None


# ----------------------------------------------------------------------------
# Windows: права, DNS-кэш, Spotify, автозапуск
# ----------------------------------------------------------------------------

def is_admin():
    try:
        return bool(ctypes.windll.shell32.IsUserAnAdmin())
    except Exception:
        return True  # не Windows — считаем, что прав достаточно


def request_elevation():
    """Перезапуск от имени администратора. True — если запущена копия с правами."""
    if os.name != "nt":
        return False
    if is_admin() or "--elevated" in sys.argv:
        return False
    params = '"{}" --elevated'.format(SCRIPT_PATH)
    rc = ctypes.windll.shell32.ShellExecuteW(None, "runas", sys.executable,
                                             params, None, 1)
    return rc > 32


def flush_dns():
    if os.name != "nt":
        return True
    try:
        ipconfig = Path(os.environ.get("SystemRoot", r"C:\Windows")) / "System32" / "ipconfig.exe"
        result = subprocess.run([str(ipconfig), "/flushdns"],
                                 capture_output=True, timeout=15)
        return result.returncode == 0
    except Exception:
        return False


def find_spotify_exe():
    for var in ("APPDATA", "LOCALAPPDATA"):
        base = os.environ.get(var)
        if base:
            candidate = Path(base) / "Spotify" / "Spotify.exe"
            if candidate.is_file():
                return candidate
    return None


def kill_spotify():
    if os.name != "nt":
        return
    try:
        subprocess.run(["taskkill", "/IM", "Spotify.exe", "/F"],
                       capture_output=True, timeout=15)
    except Exception:
        pass


def start_spotify():
    exe = find_spotify_exe()
    if not exe:
        return False
    try:
        subprocess.Popen([str(exe)], cwd=str(exe.parent),
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return True
    except Exception:
        return False


def clear_spotify_web_cache():
    """Чистит встроенный браузер Spotify (Cache / Code Cache / GPUCache)."""
    if os.name != "nt":
        return 0
    local_env = os.environ.get("LOCALAPPDATA")
    roaming_env = os.environ.get("APPDATA")
    roots = []
    if local_env:
        local = Path(local_env)
        roots.append(local / "Spotify")
    if roaming_env:
        roots.append(Path(roaming_env) / "Spotify")
    if local_env:
        try:
            roots.extend(pkg / "LocalCache" / "Spotify"
                         for pkg in (local / "Packages").glob("SpotifyAB.SpotifyMusic_*"))
        except OSError:
            pass
    removed = 0
    for root in roots:
        if not root.is_dir():
            continue
        browser = root / "Browser"
        profiles = [browser, browser / "Default", root / "Default",
                    root / "User Data" / "Default"]
        try:
            profiles.extend(browser.glob("Profile *"))
        except OSError:
            pass
        for profile in profiles:
            for name in ("Cache", "Code Cache", "GPUCache"):
                target = profile / name
                try:
                    if target.is_dir():
                        shutil.rmtree(target, ignore_errors=True)
                        removed += 1
                except OSError:
                    pass
    return removed


TASK_NAME = "SpotifyZapretAuto"


def autostart_set(enable):
    """Создать/удалить задачу планировщика: запуск при входе с правами админа."""
    if os.name != "nt":
        return False
    try:
        if enable:
            python = sys.executable
            pythonw = Path(python).with_name("pythonw.exe")
            if pythonw.is_file():
                python = str(pythonw)
            cmd = '"{}" "{}" --minimized'.format(python, SCRIPT_PATH)
            result = subprocess.run(
                ["schtasks", "/Create", "/F", "/TN", TASK_NAME,
                 "/TR", cmd, "/SC", "ONLOGON", "/RL", "HIGHEST"],
                capture_output=True, timeout=20)
            return result.returncode == 0
        result = subprocess.run(["schtasks", "/Delete", "/F", "/TN", TASK_NAME],
                                capture_output=True, timeout=20)
        if result.returncode == 0:
            return True
        stderr = result.stderr.decode("utf-8", "replace").lower() if result.stderr else ""
        return "не найдена" in stderr or "not found" in stderr or "cannot find" in stderr
    except Exception:
        return False


def autostart_enabled():
    if os.name != "nt":
        return False
    try:
        result = subprocess.run(["schtasks", "/Query", "/TN", TASK_NAME],
                                capture_output=True, timeout=15)
        return result.returncode == 0
    except Exception:
        return False


# ----------------------------------------------------------------------------
# Проверка версий исходного проекта и туннеля
# ----------------------------------------------------------------------------

def check_reference_update():
    """Проверяет релизы spotify-ip-search; возвращает имя новой версии или None."""
    try:
        req = urlreq.Request(REF_LATEST_URL, headers={"User-Agent": UA})
        with urlreq.urlopen(req, timeout=8) as resp:
            final = resp.geturl()
        m = re.search(r"/tag/v?(\d+(?:\.\d+)+)/?$", final)
        if m:
            version = m.group(1)
            known = tuple(int(x) for x in REF_KNOWN_VERSION.split("."))
            current = tuple(int(x) for x in version.split("."))
            if current > known:
                return version
    except Exception:
        pass
    return None


def tunnel_active():
    """Cloudflare 1.1.1.1 не отдаёт HTTPS Spotify: если отдаёт — работает VPN/туннель."""
    try:
        ok, _, _ = probe("open.spotify.com", "1.1.1.1", timeout=3)
        return ok
    except Exception:
        return False


# ----------------------------------------------------------------------------
# Запрет Flowseal: папка, версия, служба, обновление
# ----------------------------------------------------------------------------

def looks_like_zapret(folder):
    """Признаки папки запрета: service.bat / general*.bat / bin\\winws*.exe /
    lists\\list-general.txt (как определяет и сам пакет запрета)."""
    try:
        folder = Path(folder)
        if not folder.is_dir():
            return False
        if (folder / "service.bat").is_file():
            return True
        if any(folder.glob("bin/winws*.exe")):
            return True
        if (folder / "lists" / "list-general.txt").is_file():
            return True
        if any(p.is_file() for p in folder.glob("general*.bat")):
            return True
    except OSError:
        return False
    return False


def autodetect_zapret_folder():
    """Ищет папку запрета в типичных местах.
    Возвращает (Path, где-нашёл) или (None, None)."""
    home = Path.home()
    desktop = home / "Desktop"
    downloads = home / "Downloads"
    # README пакета: по умолчанию запрет ставится в Discord на рабочем столе
    for p in (desktop / "Discord", desktop, downloads / "Discord", Path("C:/zapret")):
        if looks_like_zapret(p):
            return p, "стандартное место"
    # иначе — папки рабочего стола и загрузок (новее — раньше)
    for base in (desktop, downloads):
        try:
            children = sorted((p for p in base.iterdir() if p.is_dir()),
                              key=lambda p: p.stat().st_mtime, reverse=True)
        except OSError:
            continue
        for p in children:
            if looks_like_zapret(p):
                return p, "нашёл в {}".format(base.name)
    return None, None


def zapret_version_file():
    """Файл с номером последней установленной версии запрета
    (совместим со старым bat-пакетом: %ProgramData%\\SpotifyZapretAuto)."""
    pd = os.environ.get("ProgramData") if os.name == "nt" else None
    if pd:
        return Path(pd) / "SpotifyZapretAuto" / "zapret_version.txt"
    return SCRIPT_PATH.with_name(".zapret_version.txt")


def save_zapret_version(version):
    try:
        path = zapret_version_file()
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(version + "\n", encoding="ascii")
    except OSError:
        pass


def read_saved_zapret_version():
    try:
        text = zapret_version_file().read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    m = re.search(r"(\d+(?:\.\d+)+)", text)
    return m.group(1) if m else None


def installed_zapret_version(folder, saved=None):
    """Установленная версия запрета: service.bat (LOCAL_VERSION) ->
    файл версии -> настройки."""
    if folder:
        sb = Path(folder) / "service.bat"
        if sb.is_file():
            try:
                with sb.open("rb") as fh:
                    head = fh.read(65536)
                m = re.search(rb'LOCAL_VERSION\s*=\s*"?(\d+(?:\.\d+)+)', head)
                if m:
                    return m.group(1).decode("ascii")
            except OSError:
                pass
    return saved or read_saved_zapret_version()


def version_tuple(version):
    try:
        return tuple(int(x) for x in str(version).strip().lstrip("vV").split("."))
    except ValueError:
        return (0,)


def latest_zapret_release():
    """Последний релиз запрета: (тег, [ссылки на zip]) или None.
    Сначала GitHub API; если лимитирует (403) — по редиректу releases/latest."""
    try:
        req = urlreq.Request(ZAPRET_API_LATEST,
                            headers={"User-Agent": UA,
                                     "Accept": "application/vnd.github+json"})
        with urlreq.urlopen(req, timeout=15) as resp:
            data = json.loads(resp.read(2_000_000).decode("utf-8", "replace"))
        tag = str(data.get("tag_name") or "").strip().lstrip("vV")
        if re.match(r"^\d+(\.\d+)+$", tag):
            urls = [asset["browser_download_url"]
                    for asset in data.get("assets", [])
                    if str(asset.get("name") or "").lower().endswith(".zip")]
            urls.append(ZAPRET_ZIPBALL_URL.format(tag=tag))
            return tag, urls
    except Exception:
        pass
    try:
        req = urlreq.Request(ZAPRET_LATEST_PAGE, headers={"User-Agent": UA})
        with urlreq.urlopen(req, timeout=15) as resp:
            final = resp.geturl()
        m = re.search(r"/releases/tag/([^/?#]+)$", final)
        if m:
            tag = unquote(m.group(1)).strip().lstrip("vV")
            if re.match(r"^\d+(\.\d+)+$", tag):
                return tag, [ZAPRET_ASSET_URL.format(tag=tag),
                             ZAPRET_ZIPBALL_URL.format(tag=tag)]
    except Exception:
        pass
    return None


def zapret_service_state():
    """(служба zapret существует, служба работает)."""
    if os.name != "nt":
        return False, False
    try:
        r = subprocess.run(["sc", "query", ZAPRET_SERVICE],
                           capture_output=True, timeout=15)
        if r.returncode != 0:
            return False, False
        text = r.stdout.decode("utf-8", "replace")
        return True, "RUNNING" in text
    except Exception:
        return False, False


def winws_commandlines():
    """Командные строки запущенных winws (оконный запрет). [] если нет."""
    if os.name != "nt":
        return []
    ps = ("Get-CimInstance Win32_Process -Filter "
          "\"Name='winws.exe' OR Name='winws2.exe'\" | "
          "ForEach-Object { $_.CommandLine }")
    try:
        r = subprocess.run(["powershell", "-NoProfile", "-Command", ps],
                           capture_output=True, timeout=25)
        lines = [l.strip() for l in
                 r.stdout.decode("utf-8", "replace").splitlines() if l.strip()]
        if lines:
            return lines
    except Exception:
        pass
    try:
        where = " OR ".join("name='{}'".format(n) for n in ZAPRET_PROC_NAMES)
        r = subprocess.run(["wmic", "process", "where", where,
                            "get", "commandline", "/value"],
                           capture_output=True, timeout=25)
        return [l.split("=", 1)[1].strip() for l in
                r.stdout.decode("utf-8", "replace").splitlines()
                if l.lower().startswith("commandline=") and "=" in l]
    except Exception:
        return []


def stop_zapret(log=None):
    """Останавливает запрет: службу (мягко) и все winws-процессы."""
    exists, running = zapret_service_state()
    if exists and running:
        try:
            subprocess.run(["sc", "stop", ZAPRET_SERVICE],
                           capture_output=True, timeout=20)
        except Exception:
            pass
        for _ in range(15):
            time.sleep(1)
            exists, running = zapret_service_state()
            if not running:
                break
        if log:
            log("служба zapret остановлена" if not running else
                "служба zapret не остановилась — закрываю принудительно")
    if os.name != "nt":
        return
    for name in ZAPRET_PROC_NAMES:
        try:
            subprocess.run(["taskkill", "/IM", name, "/F"],
                           capture_output=True, timeout=15)
        except Exception:
            pass


def split_cmdline(line):
    """Строку команды в (exe, [аргументы]); кавычки учитываются и снимаются."""
    try:
        import shlex
        parts = shlex.split(line, posix=False)
    except ValueError:
        parts = line.split()
    parts = [p.strip().strip('"').strip() for p in parts if p and p.strip()]
    if not parts:
        return None, []
    return parts[0], parts[1:]


def _norm_arg(token):
    """Аргумент winws в сравнимый вид: без кавычек, .bin — по имени файла,
    значения с % (переменные) — плейсхолдером."""
    low = token.lower().replace('"', "")
    key, sep, val = low.partition("=")
    if sep and val:
        if val.endswith(".bin"):
            val = re.split(r"[\\/]", val)[-1]
        elif "%" in val:
            val = "%"
        return key + "=" + val
    if low.endswith(".bin"):
        return "bin:" + re.split(r"[\\/]", low)[-1]
    return low


def desync_signature(args):
    """Подпись стратегии winws: все --dpi-desync/--lua-desync-параметры,
    --filter-l7 и .bin-фейки."""
    sig = set()
    for a in args:
        low = a.lower().replace('"', "")
        key = low.partition("=")[0]
        if (key.startswith("--dpi-desync") or key.startswith("--lua-desync")
                or key == "--filter-l7"):
            sig.add(_norm_arg(a))
        elif low.endswith(".bin"):
            sig.add(_norm_arg(a))
    return frozenset(sig)


def bat_winws_args(path):
    """Аргументы winws из батника: склеивает ^-строки и раскрывает его
    set-переменные (BIN/LISTS/LUA...). None, если батник не запускает winws."""
    try:
        text = path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    variables = {}
    for m in re.finditer(r'^\s*set\s+"?([A-Za-z_]\w*)=(.*?)"?\s*$',
                         text, re.M | re.I):
        name, val = m.group(1), m.group(2)
        if not val:
            continue
        val = val.replace("%~dp0", str(path.parent).rstrip("\\") + "\\")
        variables[name.upper()] = val
    joined = re.sub(r"\^\s*\r?\n\s*", " ", text)
    for line in joined.splitlines():
        low = line.lower().lstrip()
        if "winws" not in low or ".exe" not in low:
            continue
        if low.startswith("::") or low.startswith("@"):
            continue
        if any(w in low for w in ("tasklist", "taskkill", "sc create", "find ",
                                  "findstr", "echo ")):
            continue
        exe, args = split_cmdline(line)
        toks = ([exe] if exe else []) + list(args)
        idx = next((i for i, t in enumerate(toks)
                    if "winws" in t.lower() and t.lower().endswith(".exe")), None)
        if idx is None:
            continue
        if not any(t.startswith("--") for t in toks[idx + 1:]):
            continue  # упоминание winws в тексте, а не запуск
        out = []
        for t in toks[idx + 1:]:
            for name, val in variables.items():
                t = t.replace("%" + name + "%", val)
            out.append(t)
        return out
    return None


def best_bat_match(folder, old_cmdline):
    """Какой general-батник запускал такие аргументы winws (по сходству
    подписи стратегии). None, если похожего не нашлось."""
    exe, old_args = split_cmdline(old_cmdline)
    if not old_args:
        return None
    old_sig = desync_signature(old_args)
    if not old_sig:
        return None
    folder = Path(folder)
    try:
        bats = [p for p in folder.glob("*.bat")
                if p.name.lower() != "service.bat" and p.is_file()]
    except OSError:
        return None
    bats.sort(key=lambda p: (p.name.lower() != "general.bat", len(p.name), p.name))
    best, best_score = None, 0.0
    for bat in bats:
        args = bat_winws_args(bat)
        if not args:
            continue
        sig = desync_signature(args)
        if not sig:
            continue
        union = len(sig | old_sig)
        score = len(sig & old_sig) / union if union else 0.0
        if score > best_score:
            best, best_score = bat, score
    return best if best_score >= ZAPRET_MATCH_MIN else None


def restart_zapret(folder, prev, log=None):
    """Запускает запрет обратно тем способом, каким он был запущен:
    служба -> такой же батник -> winws с прежними аргументами -> ничего."""
    svc_exists, svc_running = prev.get("service", (False, False))
    if svc_running:
        try:
            r = subprocess.run(["sc", "start", ZAPRET_SERVICE],
                               capture_output=True, timeout=25)
            if r.returncode == 0:
                if log:
                    log("служба zapret запущена снова", "ok")
                return
        except Exception:
            pass
        if log:
            log("не удалось запустить службу zapret — запустите service.bat", "warn")
        return
    cmd = prev.get("winws_cmd")
    if not cmd:
        if log:
            log("запрет не был запущен — не запускаю")
        return
    folder = Path(folder)
    bat = best_bat_match(folder, cmd)
    if bat:
        if log:
            log("запускаю {} (свёрнутым окном)".format(bat.name))
        try:
            si, flags = None, 0
            if os.name == "nt":
                si = subprocess.STARTUPINFO()
                si.dwFlags |= subprocess.STARTF_USESHOWWINDOW
                si.wShowWindow = 6  # SW_MINIMIZE
                flags = subprocess.CREATE_NEW_CONSOLE
            subprocess.Popen(["cmd", "/c", "start", "", "/min", str(bat)],
                             cwd=str(folder), startupinfo=si, creationflags=flags)
            return
        except Exception as exc:
            if log:
                log("батник не запустился ({}) — поднимаю winws напрямую".format(exc),
                    "warn")
    exe, args = split_cmdline(cmd)
    exe_path = Path(exe) if exe else None
    if exe_path and not exe_path.is_absolute():
        exe_path = folder / exe_path
    if not exe_path or not exe_path.is_file():
        try:
            exe_path = next(p for p in sorted(folder.glob("bin/winws*.exe")))
        except StopIteration:
            exe_path = None
    if not exe_path or not exe_path.is_file():
        if log:
            log("не нашёл winws, чтобы поднять запрет — запустите свой general-батник",
                "err")
        return
    try:
        subprocess.Popen([str(exe_path)] + args, cwd=str(exe_path.parent),
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                          creationflags=getattr(subprocess, "DETACHED_PROCESS", 0))
        if log:
            log("winws поднят с прежними аргументами", "ok")
    except Exception as exc:
        if log:
            log("не удалось поднять winws ({}) — запустите свой general-батник".format(exc),
                "err")



# --- подбор лучшего батника: РОДНОЙ тест запрета + РОДНОЙ service.bat --------
# Как у service.bat: пункт 13 «Run Tests» только ОТКРЫВАЕТ отдельное окно
# utils\test zapret.ps1 (кнопки в него через пайп не дойдут), поэтому
# программа запускает этот родной тест-скрипт САМА и «нажимает» в нём
# 1 (Standard tests) -> 1 (All configs). Запрет сам тестирует ВСЕ
# general-варианты и пишет в utils\test results\test_results_*.txt строку
# «Best strategy: <имя>.bat» - её программа и читает. Потом номер лучшего
# варианта берётся из СПИСКА, КОТОРЫЙ САМ service.bat нарисовал в своём
# меню (прога открывает service.bat пайпом и «нажимает» 1 Install Service
# и этот номер) - службу ставит САМ service.bat.

def zapret_bat_list(folder):
    """Все *.bat кроме service* - в том же смысле, в каком их берут
    service.bat и нативный тест (числовое выравнивание имён при сортировке)."""
    folder = Path(folder)
    try:
        bats = [p for p in folder.glob("*.bat")
                if not p.name.lower().startswith("service") and p.is_file()]
    except OSError:
        return []
    bats.sort(key=lambda p: re.sub(r"(\d+)",
                                   lambda m: m.group(1).zfill(8),
                                   p.name).lower())
    return bats


def zapret_current_strategy():
    """Имя варианта службы из реестра (то, что service.bat показывает как
    CurrentStrategy). None, если службы или значения нет."""
    if os.name != "nt":
        return None
    try:
        r = subprocess.run(["reg", "query",
                            r"HKLM\System\CurrentControlSet\Services\zapret",
                            "/v", "zapret-discord-youtube"],
                           capture_output=True, timeout=15)
        if r.returncode != 0:
            return None
        text = r.stdout.decode("cp866", "replace")
        m = re.search(r"zapret-discord-youtube\s+REG_SZ\s+(.+)", text)
        return m.group(1).strip() if m else None
    except Exception:
        return None


def service_bat_piped(folder, keys, timeout=300):
    """Запускает РОДНОЙ service.bat и «нажимает кнопки»: строки keys ->
    stdin. Аргумент "admin" обязателен: без него service.bat сам
    перезапускает себя через UAC и выходит. Трюк "s0": после каждого
    действия у service.bat стоит pause - он съедает "s", меню читает
    "0" = выход; лишние "0" безвредны. Окно скрытое, вывод возвращается."""
    folder = Path(folder)
    svc = folder / "service.bat"
    if not svc.is_file():
        return ""
    cmd = 'cmd /d /c ""{}" admin"'.format(svc)
    creation = getattr(subprocess, "CREATE_NO_WINDOW", 0)
    proc = subprocess.Popen(cmd, cwd=str(folder), stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            creationflags=creation)
    try:
        proc.stdin.write("".join(k + "\r\n" for k in keys).encode("ascii"))
        proc.stdin.flush()
        proc.stdin.close()
    except Exception:
        pass
    out = b""
    try:
        out, _ = proc.communicate(timeout=timeout)
    except Exception:
        try:
            proc.kill()
        except Exception:
            pass
        try:
            out, _ = proc.communicate(timeout=10)
        except Exception:
            out = b""
    return out.decode("cp866", "replace")


def service_bat_config_numbers(folder, keys=("1", "0", "s0", "0", "0")):
    """НОМЕРА вариантов из СПИСКА, который сам service.bat рисует в
    «Install Service» (прога открывает его пайпом, нажимает 1 -> 0 = назад,
    и читает нарисованный список). Возвращает {имя.bat: номер}; имена в
    нижнем регистре. Это надёжнее пересчитывать сортировку самому."""
    out = service_bat_piped(folder, list(keys), timeout=240)
    nums = {}
    for m in re.finditer(r"(?m)^\s*(\d{1,3})\.\s+(\S[^\r\n]*?\.bat)\s*$", out):
        nums[m.group(2).strip().lower()] = int(m.group(1))
    return nums


def zapret_test_report_read(folder, before_names):
    """«Best strategy: <имя>» из САМОГО СВЕЖЕГО НОВОГО отчёта нативного
    теста (utils\test results\test_results_*.txt). None, если нового
    отчёта нет."""
    folder = Path(folder)
    res_dir = folder / "utils" / "test results"
    try:
        files = [p for p in res_dir.glob("test_results_*.txt")
                 if p.name not in before_names]
    except OSError:
        return None
    if not files:
        return None
    try:
        files.sort(key=lambda p: p.stat().st_mtime, reverse=True)
    except OSError:
        return None
    for p in files:
        try:
            rtext = p.read_text(encoding="utf-8-sig", errors="replace")
        except OSError:
            continue
        m = re.search(r"(?m)^Best (?:strategy|config):\s*(.+?)\s*$", rtext)
        if m:
            return m.group(1).strip()
    return None


def zapret_test_ipset_restore(folder):
    """Страховка: если тест оборвался посреди смены ipset - вернуть как было
    (при нормальном завершении родной тест делает это сам)."""
    folder = Path(folder)
    try:
        bak = folder / "lists" / "ipset-all.test-backup.txt"
        if bak.is_file():
            shutil.move(str(bak), str(folder / "lists" / "ipset-all.txt"))
        flag = folder / "ipset_switched.flag"
        if flag.exists():
            flag.unlink()
    except OSError:
        pass


def zapret_native_test_start(folder, log=None):
    """Запускает РОДНОЙ тест запрета utils\test zapret.ps1 (тот же файл,
    что открывает service.bat -> 13 Run Tests) ОТДЕЛЬНЫМ ВИДИМЫМ окном
    с ответами через пайп: 1 (Standard tests) -> 1 (All configs).
    Возвращает (процесс, имена_старых_отчётов) или (None, set())."""
    folder = Path(folder)
    ps1 = folder / "utils" / "test zapret.ps1"
    if not ps1.is_file():
        if log:
            log("в этом релизе запрета нет utils\\test zapret.ps1 - подбор "
                "лучшего варианта недоступен", "err")
        return None, set()
    res_dir = folder / "utils" / "test results"
    before = set()
    try:
        if res_dir.is_dir():
            before = {p.name for p in res_dir.glob("test_results_*.txt")}
    except OSError:
        pass
    creation = getattr(subprocess, "CREATE_NEW_CONSOLE", 0)
    proc = subprocess.Popen(
        ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass",
         "-File", str(ps1)],
        cwd=str(folder), stdin=subprocess.PIPE, creationflags=creation)
    try:
        proc.stdin.write(b"1\r\n1\r\n")
        proc.stdin.flush()
        proc.stdin.close()
    except Exception:
        pass
    return proc, before


def zapret_native_test_wait(proc, folder, before, log=None):
    """Ждёт родной тест: как только появился НОВЫЙ отчёт с «Best strategy» -
    даёт тесту 8 сек выйти самому (в конце он сам возвращает ipset), иначе
    закрывает окно теста. Возвращает имя лучшего варианта или None."""
    deadline = time.time() + ZAPRET_TEST_WAIT_MIN * 60
    last_beat = time.time()
    best = None
    while True:
        best = zapret_test_report_read(folder, before)
        if best:
            for _ in range(8):
                if proc.poll() is not None:
                    break
                time.sleep(1)
            if proc.poll() is None:
                try:
                    proc.kill()
                except Exception:
                    pass
                if log:
                    log("отчёт получен, окно теста закрыто", "info")
            break
        if proc.poll() is not None:
            break
        if time.time() > deadline:
            try:
                proc.kill()
            except Exception:
                pass
            time.sleep(2)
            best = zapret_test_report_read(folder, before)
            if log:
                log("тест не уложился в {} минут - окно закрыто".format(
                    ZAPRET_TEST_WAIT_MIN), "warn")
            break
        if log and time.time() - last_beat >= 120:
            last_beat = time.time()
            log("...родной тест ещё идёт (окно теста НЕ закрывайте)...", "info")
        time.sleep(5)
    try:
        proc.stdin.close()
    except Exception:
        pass
    return best


def zapret_install_service(folder, bat_name, log=None):
    """Ставит службу zapret из выбранного батника ЧЕРЕЗ РОДНОЙ service.bat
    (то же, что service.bat -> 1 Install Service -> номер варианта).
    Возвращает True, если служба стоит и работает на этом варианте."""
    folder = Path(folder)
    target = bat_name.strip().lower()
    if not target.endswith(".bat"):
        target += ".bat"
    nums = service_bat_config_numbers(folder)
    num = nums.get(target, 0)
    if not num:
        # номер берём ТОЛЬКО из списка, который нарисовал сам service.bat:
        # если список прочитать не удалось - не угадываем, воркер поднимет
        # выбранный вариант свёрнутым батником
        if log:
            log("не смог прочитать список вариантов из service.bat"
                + (" (варианта «{}» в нём нет)".format(bat_name)
                   if nums else "") + " - службу не ставлю", "err")
        return False
    if log:
        log("нажимаю в service.bat: 1 (Install Service) -> {} ({})".format(
            num, target), "sys")
    out = service_bat_piped(folder, ["1", str(num), "s0", "0", "0"], timeout=300)
    stem = target[:-4]
    deadline = time.time() + ZAPRET_SVC_WAIT_SEC
    ok = False
    while time.time() < deadline:
        exists, running = zapret_service_state()
        strat = zapret_current_strategy()
        if exists and running and strat and strat.lower() == stem.lower():
            ok = True
            break
        if exists and strat and strat.lower() == stem.lower() and not running:
            try:
                subprocess.run(["sc", "start", ZAPRET_SERVICE],
                               capture_output=True, timeout=25)
            except Exception:
                pass
        time.sleep(2)
    if not ok and log:
        tail = [l for l in out.splitlines() if l.strip()][-6:]
        log("service.bat не подтвердил установку варианта «{}»".format(
            bat_name), "err")
        for l in tail:
            log("service.bat: {}".format(l.strip()), "info")
    return ok


def download_release(urls, tmpdir, log=None):
    """Скачивает zip релиза по первой работающей ссылке. Возвращает путь."""
    errors = []
    for url in urls:
        try:
            req = urlreq.Request(url, headers={"User-Agent": UA})
            with urlreq.urlopen(req, timeout=90) as resp:
                try:
                    total = int(resp.headers.get("Content-Length") or 0)
                except ValueError:
                    total = 0
                path = Path(tmpdir) / "zapret_release.zip"
                done, mark = 0, 0.25
                with open(path, "wb") as fh:
                    while True:
                        chunk = resp.read(65536)
                        if not chunk:
                            break
                        fh.write(chunk)
                        done += len(chunk)
                        if total and done / total >= mark:
                            if log:
                                log("скачано {:.0f}% ({:.1f} из {:.1f} МБ)".format(
                                    mark * 100, done / 1e6, total / 1e6))
                            mark += 0.25
            if done < 100_000:
                raise RuntimeError("файл подозрительно мал ({:.0f} КБ)".format(done / 1e3))
            return path
        except Exception as exc:
            errors.append(errname(exc))
    raise RuntimeError("скачать не удалось ({})".format(", ".join(errors)))


def extract_release(zip_path, tmpdir):
    """Распаковывает релиз; спускается в единственную корневую папку архива."""
    out = Path(tmpdir) / "unpacked"
    out.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(str(zip_path)) as zf:
        for name in zf.namelist():
            parts = name.replace("\\", "/").split("/")
            if name.startswith(("/", "\\")) or ".." in parts:
                raise RuntimeError("подозрительный путь в архиве: " + name)
        zf.extractall(str(out))
    children = list(out.iterdir())
    if len(children) == 1 and children[0].is_dir():
        out = children[0]
    if (out / "service.bat").is_file() or (out / "bin").is_dir():
        return out
    found = list(out.glob("**/service.bat"))
    if found:
        return found[0].parent
    raise RuntimeError("в архиве нет service.bat — это не релиз запрета")


def stop_windivert_services():
    """Останавливает службы WinDivert (могут держать .sys-файлы)."""
    if os.name != "nt":
        return
    for name in ("WinDivert", "WinDivert14"):
        try:
            subprocess.run(["sc", "stop", name], capture_output=True, timeout=10)
        except Exception:
            pass


def merge_copy(src, dst, log=None):
    """Копирует релиз в папку запрета С ЗАМЕНОЙ, ничего не удаляя —
    list-general-user.txt, my_sites.txt и настройки остаются на месте.
    Возвращает (скопировано файлов, сколько заменить не удалось)."""
    src, dst = Path(src), Path(dst)
    copied, failed = 0, []
    for item in src.rglob("*"):
        rel = item.relative_to(src)
        target = dst / rel
        try:
            if item.is_dir():
                target.mkdir(parents=True, exist_ok=True)
                continue
            target.parent.mkdir(parents=True, exist_ok=True)
            try:
                if target.exists():
                    os.chmod(str(target), 0o644)   # снять «только чтение»
            except OSError:
                pass
            shutil.copy2(str(item), str(target))
            copied += 1
        except OSError:
            failed.append(rel)
    if failed:
        stop_windivert_services()
        still = []
        for rel in failed:
            try:
                target = dst / rel
                os.chmod(str(target), 0o644)
                shutil.copy2(str(src / rel), str(target))
                copied += 1
            except OSError:
                still.append(rel)
        failed = still
        if failed and log:
            log("не заменил {} файл(ов): {}".format(
                len(failed), ", ".join(str(f) for f in failed[:4])), "warn")
    return copied, len(failed)


def read_my_sites(zapret_folder=None):
    """Текст my_sites.txt; создаёт файл-шаблон (или импортирует из старого
    пакета — _spotify_auto в папке запрета)."""
    if not MY_SITES_PATH.is_file():
        try:
            legacy = None
            if zapret_folder:
                legacy = Path(zapret_folder) / "_spotify_auto" / "my_sites.txt"
            if legacy and legacy.is_file():
                MY_SITES_PATH.write_text(
                    legacy.read_text(encoding="utf-8", errors="replace"),
                    encoding="utf-8")
            else:
                MY_SITES_PATH.write_text(MY_SITES_TEMPLATE, encoding="utf-8")
        except OSError:
            pass
    try:
        return MY_SITES_PATH.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""


def normalize_domain(text):
    """Домен в нормальном виде (без схемы/пути/точки в конце) или None."""
    d = str(text).strip().lower().rstrip(".")
    d = re.sub(r"^[a-z][a-z0-9+.-]*://", "", d)
    d = d.split("/")[0].strip()
    if not re.match(r"^[a-z0-9]([a-z0-9-]*[a-z0-9])?"
                    r"(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$", d):
        return None
    return d


def desired_list_domains(zapret_folder=None):
    """Итоговые домены для user-списка: Spotify + встроенные + my_sites.txt
    (строки -домен убирают встроенные)."""
    domains = list(SPOTIFY_LIST_DOMAINS) + list(EXTRA_SITE_DOMAINS)
    removed = set()
    for raw in read_my_sites(zapret_folder).splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("-"):
            for field in line[1:].split():
                d = normalize_domain(field)
                if d:
                    removed.add(d)
            continue
        for field in line.split():
            d = normalize_domain(field)
            if d and d not in domains:
                domains.append(d)
    return [d for d in domains if d not in removed]


def sync_user_lists(folder, log=None):
    """Дописывает нужные домены в lists\\list-general-user.txt — этот список
    читают все батники и служба, и его нет в релизах (не затирается).
    Возвращает (добавлено, всего)."""
    folder = Path(folder)
    lists_dir = folder / "lists"
    try:
        lists_dir.mkdir(parents=True, exist_ok=True)
    except OSError:
        return 0, 0
    target = lists_dir / "list-general-user.txt"
    if not target.is_file():
        try:
            target.write_text("# Never leave this file empty\ndomain.example.abc\n",
                              encoding="utf-8")
        except OSError:
            return 0, 0
    try:
        lines = target.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return 0, 0
    existing = set()
    for line in lines:
        for field in line.partition("#")[0].split():
            name = field.strip().lower().rstrip(".")
            if name:
                existing.add(name)
    missing = [d for d in desired_list_domains(folder) if d not in existing]
    if missing:
        try:
            with open(target, "a", encoding="utf-8") as fh:
                fh.write("# --- added by spotify_zapret_auto {} ---\n"
                         .format(time.strftime("%d.%m.%Y")))
                for d in missing:
                    fh.write(d + "\n")
        except OSError:
            return 0, len(existing)
        if log:
            log("list-general-user.txt: +{} домен(ов) ({}{})".format(
                len(missing), ", ".join(missing[:6]),
                "…" if len(missing) > 6 else ""))
    return len(missing), len(existing) + len(missing)


def perform_zapret_update(folder, tag, urls, log=None):
    """Полное обновление запрета: скачать -> распаковать (запрет ещё работает)
    -> остановить -> скопировать с заменой -> списки -> запустить обратно.
    Возвращает True, если всё заменилось."""
    folder = Path(folder)
    tmp = tempfile.mkdtemp(prefix="sza_zapret_")
    try:
        if log:
            log("скачиваю релиз {}...".format(tag))
        zip_path = download_release(urls, tmp, log)
        if log:
            log("распаковываю...")
        src = extract_release(zip_path, tmp)
        prev = {"service": zapret_service_state(), "winws_cmd": None}
        if not prev["service"][1]:
            cmds = winws_commandlines()
            if cmds:
                prev["winws_cmd"] = cmds[0]
        if log:
            log("останавливаю запрет (запущенные файлы заменить нельзя)...")
        stop_zapret(log)
        if log:
            log("копирую с заменой в {}...".format(folder))
        copied, failed = merge_copy(src, folder, log)
        if log:
            log("заменено файлов: {}".format(copied), "ok")
        save_zapret_version(tag)
        sync_user_lists(folder, log)
        restart_zapret(folder, prev, log)
        if log:
            if failed:
                log("ГОТОВО: запрет обновлён до {} ({} файл(ов) заменить не удалось — "
                    "старые остались, попробуйте ещё раз, закрыв запрет)".format(tag, failed),
                    "warn")
            else:
                log("ГОТОВО: запрет обновлён до {}".format(tag), "ok")
        return failed == 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


# ----------------------------------------------------------------------------
# Настройки
# ----------------------------------------------------------------------------

def load_settings():
    base = {"interval_min": 30, "autocheck": True, "restart_spotify": False,
            "clear_cache": True, "autostart": False,
            "zapret_folder": None, "zapret_autocheck": True,
            "zapret_version": None}
    try:
        data = json.loads(SETTINGS_PATH.read_text(encoding="utf-8"))
        if isinstance(data, dict):
            for key in base:
                if key in data:
                    base[key] = data[key]
    except Exception:
        pass
    if base["interval_min"] not in INTERVALS:
        base["interval_min"] = 30
    return base


def save_settings(settings):
    try:
        SETTINGS_PATH.write_text(
            json.dumps(settings, ensure_ascii=False, indent=2), encoding="utf-8")
    except Exception:
        pass


# ----------------------------------------------------------------------------
# GUI
# ----------------------------------------------------------------------------

HELP_TEXT = """КАК ЭТО РАБОТАЕТ

Spotify сам закрыл доступ из России, поэтому обычный обход DPI (zapret) тут не
помогает — трюк в том, что домены Spotify в файле hosts направляются на
специальные прокси-IP, которые работают из РФ. Эти IP умирают каждые несколько
дней, и раньше вам приходилось вручную искать новые.

Что делает инструмент:
  1) ЗАПРЕТ: сам следит за релизами Flowseal/zapret-discord-youtube на GitHub
     (раз в час и при запуске). Вышла новая версия — скачивает, распаковывает,
     останавливает запрет, копирует файлы С ЗАМЕНОЙ в вашу папку запрета
     (list-general-user.txt, my_sites.txt и настройки не трогаются),
     дописывает домены Spotify и доп. сайтов в user-список и запускает запрет
     обратно: была служба — поднимет службу; был батник — найдёт ваш вариант
     (general (ALT...).bat) по аргументам запущенного winws и запустит его;
     не был запущен — не тронет.
  2) IP SPOTIFY: забирает свежие IP-кандидаты ИЗ РЕПОЗИТОРИЕВ GitHub (не из
     локального файла): обсуждение Flowseal #5552/#12444, списки GeoHide,
     dns.malw.link, Zapret-Manager, SmartDNS, публичные DNS.
  3) Проверяет каждого кандидата настоящими HTTPS-запросами ко всем 17
     доменам Spotify: вход, API, веб-плеер, обложки.
  4) Лучший IP автоматически записывается в hosts (старые мёртвые строки
     Spotify удаляются), кэш Spotify чистится, DNS сбрасывается.
  5) Каждые N минут проверяет, жив ли текущий IP. Умер — сам найдёт и
     применит новый. Замена отображается в журнале.
  6) Может запускаться вместе с Windows (планировщик задач, права
     администратора) — тогда вообще не нужно ничего трогать.
  7) Кнопка «Подобрать лучший батник» — РОДНОЙ тест запрета (тот же, что
     service.bat -> Run Tests): сама проверит ВСЕ general-варианты
     (Standard tests -> All configs), возьмёт тот, который запрет назвал
     «Best strategy», и поставит его службой через РОДНОЙ service.bat
     (1 Install Service -> номер). Окно теста открывается отдельно —
     не закрывайте его: тест идёт 5-20 минут.

ВАЖНО
  • Для записи hosts нужны права администратора — при запуске принимайте
    запрос UAC.
  • Если включён VPN, проверка IP идёт через туннель и может соврать.
    Отключите VPN, когда проверяете.
  • Ни один IP не прошёл проверку? Значит, в источниках пока нет живых —
    подождите: автопроверка повторит поиск, или посмотрите обсуждение
    https://github.com/Flowseal/zapret-discord-youtube/discussions/5552
  • «Убрать фикс» полностью удаляет все spotify-строки из hosts.
  • Обход использует чужие прокси-серверы (как и любой hosts-фикс из
    обсуждений). Не входите в них в важные аккаунты через Spotify, музыку
    слушать — можно.

ДОП. САЙТЫ И СПИСКИ ЗАПРЕТА
  • После каждого обновления запрета (и кнопкой «Обновить списки») в
    lists\\list-general-user.txt дописываются домены Spotify (обложки
    альбомов/синглов) и доп. сайтов: X, Instagram, Facebook, Reddit,
    LinkedIn, ChatGPT, TikTok, Rutracker, Grok, SoundCloud.
  • Свои сайты — файл my_sites.txt рядом со скриптом: один домен на строку
    без https://; строка -домен убирает встроенный; # — комментарий.
  • Папку запрета скрипт ищет сам (рабочий стол, загрузки); не нашёл —
    кнопка «Папка…». Пустая папка = установка запрета с нуля.
  • «Обновить запрет» ставит последний релиз всегда, даже если версия та же
    (это и установка с нуля, и принудительное обновление).
  • Работает не каждый сайт и не с каждым вариантом запрета — зависит от
    провайдера. Если сайт не открылся — перезапустите запрет другим
    general-вариантом или нажмите «Подобрать лучший батник»: программа
    сама проверит все варианты через родной тест service.bat и поставит
    лучший службой.

Идея проверок: github.com/inihan36-tech/spotify-ip-search
Обсуждения: github.com/Flowseal/zapret-discord-youtube"""


class App(tk.Tk):
    def __init__(self):
        super().__init__()
        self.settings = load_settings()
        self.events = []
        self.busy = False
        self.last_check = None
        self.next_check_at = time.time() + 5   # первая проверка почти сразу
        self.admin = is_admin()
        # запрет Flowseal
        self.zbusy = False
        self.next_zapret_check_at = time.time() + 25   # и запрет проверим сразу
        self._last_zfolder = None
        self._last_zver = None
        self._last_zlatest = None
        self._zfolder_warned = False

        self.title(APP_NAME)
        self.configure(bg=BG)
        self.geometry("860x780")
        self.minsize(800, 680)

        self._build()
        self._log("Spotify Zapret Auto {} запущен{}".format(
            TOOL_VERSION, "" if self.admin else
            " (БЕЗ прав администратора: hosts изменить не смогу)"),
            "sys" if self.admin else "warn")

        self.after(100, self._poll)
        self.after(1000, self._tick)
        self.after(300, self._startup)

    # ------------------------------------------------------------------ UI --
    def _build(self):
        # шапка
        header = tk.Frame(self, bg=PANEL, highlightbackground=BORDER,
                          highlightthickness=1)
        header.pack(fill="x", padx=10, pady=(10, 6))
        inner = tk.Frame(header, bg=PANEL)
        inner.pack(fill="x", padx=14, pady=10)
        canvas = tk.Canvas(inner, width=22, height=22, bg=PANEL,
                           highlightthickness=0)
        canvas.pack(side="left")
        canvas.create_oval(2, 2, 20, 20, fill=SPOTIFY, outline="")
        canvas.create_arc(4, 4, 18, 18, start=95, extent=200,
                          style="arc", outline=BG, width=2)
        tk.Label(inner, text=APP_NAME, bg=PANEL, fg=FG,
                 font=FONT_TITLE).pack(side="left", padx=(10, 8))
        tk.Label(inner, text="IP для Spotify из репозиториев + автообновление запрета Flowseal",
                 bg=PANEL, fg=MUTED, font=FONT).pack(side="left")

        # карточка статуса
        card = tk.Frame(self, bg=PANEL, highlightbackground=BORDER,
                        highlightthickness=1)
        card.pack(fill="x", padx=10, pady=6)
        box = tk.Frame(card, bg=PANEL)
        box.pack(fill="x", padx=14, pady=10)

        row1 = tk.Frame(box, bg=PANEL)
        row1.pack(fill="x")
        self.dot = tk.Canvas(row1, width=16, height=16, bg=PANEL,
                             highlightthickness=0)
        self.dot.pack(side="left")
        self.status_label = tk.Label(row1, text="Ожидание проверки...",
                                     bg=PANEL, fg=FG, font=FONT_BOLD)
        self.status_label.pack(side="left", padx=(8, 0))
        self._set_dot("gray")

        self.ip_label = tk.Label(box, text="IP: не установлен",
                                 bg=PANEL, fg=MUTED, font=("Segoe UI", 11))
        self.ip_label.pack(anchor="w", pady=(8, 0))
        self.time_label = tk.Label(
            box, text="Проверено: — · следующая проверка: —",
            bg=PANEL, fg=MUTED, font=FONT)
        self.time_label.pack(anchor="w", pady=(4, 0))

        # кнопки
        btns = tk.Frame(self, bg=BG)
        btns.pack(fill="x", padx=10, pady=6)
        self.btn_full = self._btn(btns, "Проверить и обновить IP",
                                  self._on_full, primary=True)
        self.btn_test = self._btn(btns, "Тест текущего IP", self._on_test)
        self.btn_remove = self._btn(btns, "Убрать фикс", self._on_remove)
        self.btn_discuss = self._btn(btns, "Обсуждение #5552", self._on_discuss)
        self.btn_help = self._btn(btns, "Справка", self._on_help)
        self.btn_full.pack(side="left")
        for b in (self.btn_test, self.btn_remove, self.btn_discuss, self.btn_help):
            b.pack(side="left", padx=(8, 0))

        # ручной IP
        manual = tk.Frame(self, bg=PANEL, highlightbackground=BORDER,
                         highlightthickness=1)
        manual.pack(fill="x", padx=10, pady=6)
        mrow = tk.Frame(manual, bg=PANEL)
        mrow.pack(fill="x", padx=14, pady=10)
        tk.Label(mrow, text="IP вручную:", bg=PANEL, fg=FG,
                 font=FONT).pack(side="left")
        self.ip_entry = tk.Entry(mrow, bg=INPUT, fg=FG, font=FONT_MONO,
                                 insertbackground=FG, relief="flat",
                                 highlightbackground=BORDER,
                                 highlightcolor=BLUE, width=18)
        self.ip_entry.pack(side="left", padx=8)
        self.btn_manual = self._btn(mrow, "Проверить и применить",
                                    self._on_manual)
        self.btn_manual.pack(side="left")
        tk.Label(mrow, text="если нашли IP в обсуждении сами",
                 bg=PANEL, fg=MUTED, font=FONT).pack(side="left", padx=8)

        # запрет Flowseal: автообновление
        zcard = tk.Frame(self, bg=PANEL, highlightbackground=BORDER,
                         highlightthickness=1)
        zcard.pack(fill="x", padx=10, pady=6)
        zbox = tk.Frame(zcard, bg=PANEL)
        zbox.pack(fill="x", padx=14, pady=10)
        ztitle = tk.Frame(zbox, bg=PANEL)
        ztitle.pack(fill="x")
        tk.Label(ztitle, text="Запрет Flowseal — автообновление",
                 bg=PANEL, fg=FG, font=FONT_BOLD).pack(side="left")
        tk.Label(ztitle, text="zapret-discord-youtube",
                 bg=PANEL, fg=MUTED, font=FONT).pack(side="left", padx=8)
        self.zfolder_label = tk.Label(zbox, text="Папка запрета: ищу…",
                                      bg=PANEL, fg=MUTED, font=FONT)
        self.zfolder_label.pack(anchor="w", pady=(6, 0))
        self.zver_label = tk.Label(zbox, text="Версия: — · на GitHub: —",
                                   bg=PANEL, fg=MUTED, font=FONT)
        self.zver_label.pack(anchor="w", pady=(4, 0))
        zbtns = tk.Frame(zbox, bg=PANEL)
        zbtns.pack(fill="x", pady=(8, 0))
        self.btn_zcheck = self._btn(zbtns, "Проверить обновления",
                                    self._on_zcheck, primary=True)
        self.btn_zforce = self._btn(zbtns, "Обновить запрет", self._on_zforce)
        self.btn_zfolder = self._btn(zbtns, "Папка…", self._on_zfolder)
        self.btn_zlists = self._btn(zbtns, "Обновить списки", self._on_zlists)
        self.btn_zcheck.pack(side="left")
        for b in (self.btn_zforce, self.btn_zfolder, self.btn_zlists):
            b.pack(side="left", padx=(8, 0))
        self.zauto_var = tk.BooleanVar(value=bool(self.settings.get("zapret_autocheck",
                                                                    True)))
        tk.Checkbutton(zbtns, text="следить (раз в час)", variable=self.zauto_var,
                       command=self._on_settings_change, bg=PANEL, fg=FG,
                       selectcolor=INPUT, activebackground=PANEL,
                       activeforeground=FG, font=FONT).pack(side="left", padx=14)
        zbtns2 = tk.Frame(zbox, bg=PANEL)
        zbtns2.pack(fill="x", pady=(8, 0))
        self.btn_zbest = self._btn(zbtns2, "Подобрать лучший батник",
                                   self._on_zbest)
        self.btn_zbest.pack(side="left")
        tk.Label(zbtns2, text="родной тест service.bat сам проверит все "
                              "general-варианты и лучший поставит службой "
                              "(5-20 минут)",
                 bg=PANEL, fg=MUTED, font=FONT).pack(side="left", padx=8)

        # настройки
        style = ttk.Style(self)
        try:
            style.theme_use("clam")
        except tk.TclError:
            pass
        style.configure("TCombobox", fieldbackground=INPUT, background=BTN2,
                        foreground=FG, arrowcolor=FG, bordercolor=BORDER,
                        lightcolor=BORDER, darkcolor=BORDER)
        self.option_add("*TCombobox*Listbox.background", INPUT)
        self.option_add("*TCombobox*Listbox.foreground", FG)
        self.option_add("*TCombobox*Listbox.selectBackground", BORDER)
        self.option_add("*TCombobox*Listbox.selectForeground", FG)
        opts = tk.Frame(self, bg=PANEL, highlightbackground=BORDER,
                        highlightthickness=1)
        opts.pack(fill="x", padx=10, pady=6)
        orow = tk.Frame(opts, bg=PANEL)
        orow.pack(fill="x", padx=14, pady=10)
        self.auto_var = tk.BooleanVar(value=bool(self.settings["autocheck"]))
        tk.Checkbutton(orow, text="Автопроверка каждые", variable=self.auto_var,
                       command=self._on_settings_change, bg=PANEL, fg=FG,
                       selectcolor=INPUT, activebackground=PANEL,
                       activeforeground=FG, font=FONT).pack(side="left")
        self.interval_var = tk.StringVar(value=str(self.settings["interval_min"]))
        combo = ttk.Combobox(orow, textvariable=self.interval_var, width=5,
                             values=[str(i) for i in INTERVALS], state="readonly")
        combo.pack(side="left", padx=6)
        combo.bind("<<ComboboxSelected>>", lambda e: self._on_settings_change())
        tk.Label(orow, text="мин", bg=PANEL, fg=MUTED,
                 font=FONT).pack(side="left", padx=(0, 14))
        self.restart_var = tk.BooleanVar(value=bool(self.settings["restart_spotify"]))
        tk.Checkbutton(orow, text="Перезапускать Spotify при замене",
                       variable=self.restart_var,
                       command=self._on_settings_change, bg=PANEL, fg=FG,
                       selectcolor=INPUT, activebackground=PANEL,
                       activeforeground=FG, font=FONT).pack(side="left")
        orow2 = tk.Frame(opts, bg=PANEL)
        orow2.pack(fill="x", padx=14, pady=(0, 10))
        self.autostart_var = tk.BooleanVar(value=bool(self.settings["autostart"]))
        self.autostart_btn = tk.Checkbutton(
            orow2, text="Запускать при включении ПК (автозапуск, планировщик)",
            variable=self.autostart_var, command=self._on_autostart_toggle,
            bg=PANEL, fg=FG, selectcolor=INPUT, activebackground=PANEL,
            activeforeground=FG, font=FONT)
        self.autostart_btn.pack(side="left")
        self.cache_var = tk.BooleanVar(value=bool(self.settings["clear_cache"]))
        tk.Checkbutton(orow2, text="Чистить кэш Spotify", variable=self.cache_var,
                       command=self._on_settings_change, bg=PANEL, fg=FG,
                       selectcolor=INPUT, activebackground=PANEL,
                       activeforeground=FG, font=FONT).pack(side="left", padx=14)

        # журнал
        logbox = tk.Frame(self, bg=PANEL, highlightbackground=BORDER,
                          highlightthickness=1)
        logbox.pack(fill="both", expand=True, padx=10, pady=(6, 10))
        tk.Label(logbox, text="Журнал", bg=PANEL, fg=MUTED,
                 font=FONT_BOLD).pack(anchor="w", padx=14, pady=(8, 0))
        self.log = scrolledtext.ScrolledText(
            logbox, bg=INPUT, fg=FG, font=FONT_MONO, relief="flat", wrap="word",
            state="disabled", insertbackground=FG, height=12,
            selectbackground=BORDER)
        self.log.pack(fill="both", expand=True, padx=14, pady=(6, 12))
        for tag, color in (("info", MUTED), ("ok", "#3fb950"),
                           ("warn", YELLOW), ("err", RED), ("sys", BLUE)):
            self.log.tag_configure(tag, foreground=color)

    def _btn(self, parent, text, command, primary=False):
        btn = tk.Button(parent, text=text, command=command,
                        bg=GREEN if primary else BTN2,
                        fg="#ffffff" if primary else FG,
                        activebackground=GREEN_HOVER if primary else BTN2_HOVER,
                        activeforeground="#ffffff" if primary else FG,
                        relief="flat", borderwidth=0, padx=14, pady=6,
                        font=FONT_BOLD if primary else FONT, cursor="hand2")
        return btn

    def _set_dot(self, color):
        self.dot.delete("all")
        palette = {"green": SPOTIFY, "yellow": YELLOW, "red": RED,
                   "blue": BLUE, "gray": MUTED}
        c = palette.get(color, MUTED)
        self.dot.create_oval(2, 2, 14, 14, fill=c, outline="")

    # ------------------------------------------------------------- события --
    def _log(self, message, kind="info"):
        stamp = time.strftime("%H:%M:%S")
        self.events.append({"t": "log", "msg": "[{}] {}".format(stamp, message),
                            "kind": kind})

    def _status(self, state, text, ip=None, cov=None):
        self.events.append({"t": "status", "state": state, "text": text,
                            "ip": ip, "cov": cov})

    def _poll(self):
        while self.events:
            ev = self.events.pop(0)
            kind = ev["t"]
            if kind == "log":
                self.log.configure(state="normal")
                self.log.insert("end", ev["msg"] + "\n", ev["kind"])
                self.log.see("end")
                self.log.configure(state="disabled")
            elif kind == "status":
                color = {"ok": "green", "warn": "yellow", "dead": "red",
                         "checking": "blue", "none": "gray"}.get(ev["state"], "gray")
                self._set_dot(color)
                self.status_label.configure(text=ev["text"])
                if ev.get("ip"):
                    cov = ev.get("cov")
                    self.ip_label.configure(
                        text="IP: {}{}".format(
                            ev["ip"],
                            " · {} из {} доменов прошли проверку".format(cov, len(TARGETS))
                            if cov is not None else ""),
                        fg=FG)
                else:
                    self.ip_label.configure(text="IP: не установлен", fg=MUTED)
            elif kind == "autostart_state":
                self.autostart_var.set(bool(ev["enabled"]))
            elif kind == "zstate":
                fld = ev.get("folder")
                if fld:
                    self.zfolder_label.configure(text="Папка запрета: {}".format(fld),
                                                 fg=FG)
                else:
                    self.zfolder_label.configure(
                        text="Папка запрета: не найдена — укажите кнопкой «Папка…» "
                             "(пустая папка = установка с нуля)", fg=YELLOW)
                parts = []
                if ev.get("installed"):
                    parts.append("установлена {}".format(ev["installed"]))
                if ev.get("latest"):
                    parts.append("на GitHub {}".format(ev["latest"]))
                if ev.get("note"):
                    parts.append(ev["note"])
                self.zver_label.configure(
                    text=" · ".join(parts) if parts else "Версия: — · на GitHub: —",
                    fg=FG if parts else MUTED)
                if ev.get("busy") is not None:
                    state = "disabled" if ev["busy"] else "normal"
                    self.btn_zcheck.configure(state=state)
                    self.btn_zforce.configure(state=state)
                    self.btn_zlists.configure(state=state)
                    self.btn_zbest.configure(state=state)
            elif kind == "bell":
                self.bell()
        self.after(100, self._poll)

    def _tick(self):
        now = time.time()
        if (not self.busy and self.auto_var.get()
                and now >= self.next_check_at):
            self._start_quick()
        if (not self.zbusy and self.zauto_var.get()
                and now >= self.next_zapret_check_at):
            threading.Thread(target=self._zapret_check_worker, daemon=True).start()
        if self.last_check:
            remaining = max(0, int(self.next_check_at - now))
            mm, ss = divmod(remaining, 60)
            self.time_label.configure(
                text="Проверено: {} · следующая проверка через {:02d}:{:02d}".format(
                    time.strftime("%H:%M:%S", time.localtime(self.last_check)),
                    mm, ss))
        self.after(1000, self._tick)

    def _startup(self):
        threading.Thread(target=self._bg_autostart_state, daemon=True).start()
        threading.Thread(target=self._bg_ref_check, daemon=True).start()
        threading.Thread(target=self._bg_zapret_init, daemon=True).start()
        self._log("первая проверка — сейчас...", "sys")

    def _bg_autostart_state(self):
        enabled = autostart_enabled()
        self.events.append({"t": "autostart_state", "enabled": enabled})

    def _bg_ref_check(self):
        version = check_reference_update()
        if version:
            self._log("у скрипта-исходника (inihan36-tech/spotify-ip-search) "
                      "вышла новая версия v{} — гляньте его страницу релизов".format(version),
                      "sys")

    def _bg_zapret_init(self):
        folder = self._resolve_zapret_folder()
        cur = None
        if folder:
            cur = installed_zapret_version(folder, self.settings.get("zapret_version"))
            self._last_zver = cur
        self._zstate_push()

    # ------------------------------------------------------------ действия --
    def _guard(self):
        if self.busy:
            self._log("уже идёт проверка — подождите", "warn")
            return True
        return False

    def _on_full(self):
        if self._guard():
            return
        self._start_full(auto=False)

    def _on_test(self):
        if self._guard():
            return
        threading.Thread(target=self._test_worker, daemon=True).start()

    def _on_remove(self):
        if self._guard():
            return
        if not self.admin:
            self._log("нужны права администратора — перезапустите от имени админа", "err")
            return
        self._log("убираю фикс: удаляю spotify-строки из hosts...", "sys")
        changed = remove_fix_from_hosts()
        flush_dns()
        self._status("none", "Фикс удалён. Spotify будет ходить напрямую")
        self._log("готово: hosts очищен от spotify-строк, DNS-кэш сброшен"
                  if changed else "spotify-строк в hosts и не было", "ok")
        self.last_check = time.time()
        self._reset_next()

    def _on_discuss(self):
        import webbrowser
        webbrowser.open(DISCUSSIONS["обсуждение #5552"])

    def _on_help(self):
        import tkinter.messagebox as mb
        mb.showinfo(APP_NAME + " — справка", HELP_TEXT)

    def _on_manual(self):
        if self._guard():
            return
        raw = self.ip_entry.get().strip()
        ip = public_ipv4(raw)
        if not ip:
            self._log("«{}» не похож на публичный IPv4".format(raw), "err")
            return
        threading.Thread(target=self._manual_worker, args=(ip,),
                         daemon=True).start()

    def _on_settings_change(self):
        self.settings["autocheck"] = bool(self.auto_var.get())
        try:
            interval = int(self.interval_var.get())
        except ValueError:
            interval = 30
        if interval not in INTERVALS:
            interval = 30
        self.settings["interval_min"] = interval
        self.settings["restart_spotify"] = bool(self.restart_var.get())
        self.settings["clear_cache"] = bool(self.cache_var.get())
        self.settings["zapret_autocheck"] = bool(self.zauto_var.get())
        save_settings(self.settings)
        if self.last_check:
            self._reset_next()

    def _on_autostart_toggle(self):
        want = self.autostart_var.get()
        if os.name != "nt":
            self._log("автозапуск работает только в Windows", "warn")
            self.autostart_var.set(False)
            return
        if want and not self.admin:
            self._log("для автозапуска нужны права администратора", "err")
            self.autostart_var.set(False)
            return
        self._log("настраиваю автозапуск..." if want else "удаляю автозапуск...", "sys")
        ok = autostart_set(want)
        if ok:
            self._log("автозапуск {}".format("включён" if want else "выключен"), "ok")
            self.settings["autostart"] = want
            save_settings(self.settings)
        else:
            self._log("не удалось изменить автозапуск через планировщик", "err")
            self.autostart_var.set(not want)

    def _reset_next(self):
        self.next_check_at = time.time() + self.settings["interval_min"] * 60

    # --------------------------------------------------- фоновые проверки --
    def _start_quick(self):
        if self.busy:
            return
        threading.Thread(target=self._quick_worker, daemon=True).start()

    def _start_full(self, auto):
        threading.Thread(target=self._full_worker, args=(auto,),
                         daemon=True).start()

    def _quick_worker(self):
        self.busy = True
        try:
            current = current_hosts_ip()
            if not current:
                self._log("в hosts нет spotify-IP — запускаю полный поиск", "sys")
                self._full_worker(auto=True)
                return
            self._status("checking", "Проверяю текущий IP...")
            ok, warn = 0, 0
            for domain in CORE_DOMAINS:
                passed, why, _ = probe(domain, current)
                ok += passed
                if not passed:
                    warn += 1
            if ok >= 4:
                self._status("ok", "Работает", current, None)
                self._log("текущий IP {} жив (4/4 основных домена)".format(current), "ok")
            elif ok == 3:
                self._status("warn", "Работает частично", current, None)
                self._log("текущий IP {} отвечает на 3 из 4 доменов — наблюдаю".format(current), "warn")
            else:
                self._log("текущий IP {} не отвечает ({}/4) — ищу новый".format(current, ok), "warn")
                self._full_worker(auto=True)
                return
        except Exception as exc:
            self._log("ошибка проверки: {}".format(exc), "err")
            self._status("dead", "Ошибка проверки")
        finally:
            self.busy = False
            self.last_check = time.time()
            self._reset_next()

    def _full_worker(self, auto):
        self.busy = True
        try:
            self._status("checking", "Ищу рабочий IP в репозиториях...")
            current = current_hosts_ip()
            if auto and current:
                self._log("текущий IP {} мёртв — замена необходима".format(current), "warn")
            if tunnel_active():
                self._log("ВНИМАНИЕ: похоже, включён VPN/туннель — проверка IP "
                          "идёт через него и может быть неточной", "warn")

            candidates = gather_candidates(self._log)
            if not candidates:
                self._log("ни один источник не дал IP — проверьте интернет "
                          "(или включите zapret, если GitHub не открывается)", "err")
                self._status("dead", "Источники недоступны")
                return
            self._log("кандидатов к проверке: {}".format(len(candidates)), "sys")

            best = None       # ((покрытие, -скорость, -приоритет), ip, passed)
            ordered_results = []
            with ThreadPoolExecutor(max_workers=8) as pool:
                futures = [(idx, pool.submit(check_candidate, ip))
                           for idx, (ip, _src) in enumerate(candidates)]
                for idx, future in futures:
                    ordered_results.append((idx, future.result()))
            for idx, (ip, core_ok, full_ok, avg, passed) in ordered_results:
                if full_ok > 0:
                    mark = "ok" if full_ok >= MIN_APPLY_DOMAINS else "warn"
                    self._log("кандидат {}: {}/17 доменов, {:.0f} мс{}".format(
                        ip, full_ok, avg,
                        "" if full_ok >= MIN_APPLY_DOMAINS else " — мало"), mark)
                    key = (full_ok, -avg, -idx)
                    if best is None or key > best[0]:
                        best = (key, ip, passed)
                elif core_ok:
                    self._log("кандидат {}: только {}/4 основных доменов".format(ip, core_ok), "warn")

            if best is None:
                self._log("рабочих IP не найдено. Живых прокси в источниках нет — "
                          "подождите немного, автопроверка повторит поиск", "err")
                self._status("dead", "Рабочий IP не найден")
                return

            ip, passed = best[1], best[2]
            if ip == current:
                self._status("ok", "Работает (обновлён)", current, len(passed))
                self._log("лучший IP — текущий {}, ничего не меняю".format(ip), "ok")
                return
            if not self.admin:
                self._log("найден рабочий IP {}, но нет прав на запись hosts — "
                          "перезапустите от имени администратора".format(ip), "err")
                self._status("warn", "Найден IP {}, нет прав".format(ip), ip, len(passed))
                return

            self._log("применяю {}: {}/17 доменов...".format(ip, len(passed)), "sys")
            if self.settings.get("restart_spotify"):
                kill_spotify()
                self._log("Spotify закрыт для замены", "info")
            changed = apply_ip_to_hosts(ip, passed)
            if self.settings.get("clear_cache"):
                removed = clear_spotify_web_cache()
                self._log("кэш Spotify очищен (папок: {})".format(removed), "info")
            flush_dns()
            if self.settings.get("restart_spotify") and not start_spotify():
                self._log("не нашёл Spotify.exe — запустите плеер сами "
                          "(обычно %APPDATA%\\Spotify\\Spotify.exe)", "warn")
            self._status("ok", "Работает (обновлён)", ip, len(passed))
            self._log("ГОТОВО: hosts обновлён{} — {} -> {}".format(
                "" if changed else " (изменений не потребовалось)", current or "нет", ip), "ok")
            if current and ip != current:
                self.events.append({"t": "bell"})
        except Exception as exc:
            self._log("ошибка поиска: {}".format(exc), "err")
            self._status("dead", "Ошибка поиска")
        finally:
            self.busy = False
            self.last_check = time.time()
            self._reset_next()

    def _test_worker(self):
        self.busy = True
        try:
            current = current_hosts_ip()
            if not current:
                self._log("в hosts нет spotify-IP — тестировать нечего", "warn")
                self._status("none", "Фикс не установлен")
                return
            self._status("checking", "Тестирую текущий IP...")
            self._log("полный тест {} на всех {} доменах...".format(current, len(TARGETS)), "sys")
            passed, avg, domains = check_manual_ip(current)
            if passed >= MIN_APPLY_DOMAINS:
                self._status("ok", "Работает", current, passed)
                self._log("тест: {}/{} доменов, {:.0f} мс — жив".format(
                    passed, len(TARGETS), avg), "ok")
            elif passed:
                self._status("warn", "Работает частично", current, passed)
                self._log("тест: {}/{} доменов — частично, возможны проблемы "
                          "с обложками/входом".format(passed, len(TARGETS)), "warn")
            else:
                self._status("dead", "IP мёртв", current, passed)
                self._log("тест: 0/{} — IP мёртв, нажмите «Проверить и обновить IP»".format(
                    len(TARGETS)), "err")
        except Exception as exc:
            self._log("ошибка теста: {}".format(exc), "err")
        finally:
            self.busy = False
            self.last_check = time.time()
            self._reset_next()

    def _manual_worker(self, ip):
        self.busy = True
        try:
            self._status("checking", "Проверяю {}...".format(ip))
            self._log("проверяю вручную указанный IP {} на {} доменах...".format(
                ip, len(TARGETS)), "sys")
            passed, avg, domains = check_manual_ip(ip)
            if passed >= MIN_APPLY_DOMAINS:
                if not self.admin:
                    self._log("IP прошёл {}/17, но нет прав на hosts — "
                              "перезапустите от админа".format(passed), "err")
                    self._status("warn", "Найден IP, нет прав", ip, passed)
                    return
                if self.settings.get("restart_spotify"):
                    kill_spotify()
                apply_ip_to_hosts(ip, domains)
                if self.settings.get("clear_cache"):
                    clear_spotify_web_cache()
                flush_dns()
                if self.settings.get("restart_spotify") and not start_spotify():
                    self._log("Spotify.exe не найден — запустите плеер сами", "warn")
                self._status("ok", "Работает (ваш IP)", ip, passed)
                self._log("применён ваш IP {}: {}/17 доменов".format(ip, passed), "ok")
            else:
                self._log("IP {} не прошёл: {}/{} — применять не буду".format(
                    ip, passed, len(TARGETS)), "err")
                self._status("warn", "IP не прошёл проверку", ip, passed)
        except Exception as exc:
            self._log("ошибка: {}".format(exc), "err")
        finally:
            self.busy = False
            self.last_check = time.time()
            self._reset_next()

    # --------------------------------------------------- запрет Flowseal --
    def _zstate_push(self, note=None, busy=None):
        self.events.append({"t": "zstate", "folder": self._last_zfolder,
                            "installed": self._last_zver,
                            "latest": self._last_zlatest,
                            "note": note, "busy": busy})

    def _zguard(self):
        if self.zbusy:
            self._log("запрет: уже идёт операция — подождите", "warn")
            return True
        return False

    def _resolve_zapret_folder(self):
        saved = self.settings.get("zapret_folder")
        if saved and looks_like_zapret(Path(saved)):
            self._zfolder_warned = False
            self._last_zfolder = saved
            return Path(saved)
        if saved:
            self._log("сохранённая папка запрета ({}) не похожа на папку запрета — "
                      "ищу заново".format(saved), "warn")
            self.settings["zapret_folder"] = None
        found, where = autodetect_zapret_folder()
        if found:
            self.settings["zapret_folder"] = str(found)
            save_settings(self.settings)
            self._last_zfolder = str(found)
            self._zfolder_warned = False
            self._log("запрет: папка {} ({})".format(found, where), "sys")
            return found
        return None

    def _zapret_check_worker(self):
        if self.zbusy:
            return
        self.zbusy = True
        self._zstate_push(note="проверяю GitHub…", busy=True)
        try:
            folder = self._resolve_zapret_folder()
            if not folder:
                if not self._zfolder_warned:
                    self._log("запрет: папка не найдена — нажмите «Папка…» и укажите её "
                              "(пустая папка = установка запрета с нуля)", "warn")
                    self._zfolder_warned = True
            rel = latest_zapret_release()
            if not rel:
                self._log("запрет: GitHub не отвечает — проверю позже", "warn")
                return
            tag, urls = rel
            self._last_zlatest = tag
            if not folder:
                self._zstate_push(busy=False)
                return
            cur = installed_zapret_version(folder, self.settings.get("zapret_version"))
            self._last_zver = cur
            if cur is None:
                # версию в папке определить не вышло — просто запомнить последнюю
                save_zapret_version(tag)
                self.settings["zapret_version"] = tag
                save_settings(self.settings)
                self._log("запрет: версию в папке определить не удалось — запомнил "
                          "последнюю {} (обновлюсь при следующем релизе; принудительно "
                          "— кнопка «Обновить запрет»)".format(tag), "sys")
                self._zstate_push(busy=False)
                return
            if version_tuple(tag) > version_tuple(cur):
                self._log("запрет: вышло обновление {} -> {}".format(cur, tag), "sys")
                self._zapret_perform(folder, tag, urls)
            else:
                self._log("запрет: {} — актуально (на GitHub {})".format(cur, tag), "ok")
                self._zstate_push(busy=False)
        except Exception as exc:
            self._log("запрет: ошибка проверки ({})".format(exc), "err")
        finally:
            self.zbusy = False
            self.next_zapret_check_at = time.time() + ZAPRET_CHECK_PERIOD
            self._zstate_push(busy=False)

    def _zapret_force_worker(self):
        if self._zguard():
            return
        self.zbusy = True
        self._zstate_push(note="обновляю…", busy=True)
        try:
            folder = self._resolve_zapret_folder()
            if not folder:
                self._log("запрет: папка не настроена — сначала кнопка «Папка…»", "err")
                return
            rel = latest_zapret_release()
            if not rel:
                self._log("запрет: GitHub не отвечает — попробуйте позже", "err")
                return
            tag, urls = rel
            self._last_zlatest = tag
            cur = installed_zapret_version(folder, self.settings.get("zapret_version"))
            self._last_zver = cur
            self._log("запрет: принудительно ставлю {}".format(tag), "sys")
            self._zapret_perform(folder, tag, urls)
        except Exception as exc:
            self._log("запрет: ошибка обновления ({})".format(exc), "err")
        finally:
            self.zbusy = False
            self.next_zapret_check_at = time.time() + ZAPRET_CHECK_PERIOD
            self._zstate_push(busy=False)

    def _zapret_perform(self, folder, tag, urls):
        try:
            perform_zapret_update(folder, tag, urls, self._log)
            self._last_zver = tag
            self._last_zlatest = tag
            self.settings["zapret_version"] = tag
            save_settings(self.settings)
        except Exception as exc:
            self._log("запрет: обновление не удалось ({})".format(exc), "err")

    def _zapret_lists_worker(self):
        if self._zguard():
            return
        self.zbusy = True
        try:
            folder = self._resolve_zapret_folder()
            if not folder:
                self._log("запрет: папка не найдена — списки обновлять некуда", "err")
                return
            added, total = sync_user_lists(folder, self._log)
            if added:
                self._log("списки обновлены (+{} домен(ов), всего {}). Перезапустите "
                          "запрет (или кнопка «Обновить запрет»), чтобы применилось"
                          .format(added, total), "ok")
            else:
                self._log("списки уже актуальны ({} домен(ов))".format(total), "ok")
        except Exception as exc:
            self._log("запрет: ошибка списков ({})".format(exc), "err")
        finally:
            self.zbusy = False
            self._zstate_push()

    def _on_zcheck(self):
        if self._zguard():
            return
        threading.Thread(target=self._zapret_check_worker, daemon=True).start()

    def _on_zforce(self):
        if self._zguard():
            return
        threading.Thread(target=self._zapret_force_worker, daemon=True).start()

    def _on_zlists(self):
        if self._zguard():
            return
        threading.Thread(target=self._zapret_lists_worker, daemon=True).start()

    def _on_zbest(self):
        if self._zguard():
            return
        threading.Thread(target=self._zapret_best_worker, daemon=True).start()

    def _zapret_best_restore(self, folder, prev, prev_strategy,
                             prefer_bat=None):
        """Вернуть обход, если подбор не удался: выбранный (или прежний)
        вариант - свёрнутым батником, иначе как было до подбора."""
        if not folder:
            return
        folder = Path(folder)
        name = None
        if prefer_bat:
            name = (prefer_bat if prefer_bat.lower().endswith(".bat")
                    else prefer_bat + ".bat")
        elif prev_strategy:
            for b in zapret_bat_list(folder):
                if b.stem.lower() == prev_strategy.lower():
                    name = b.name
                    break
        if name and (folder / name).is_file():
            try:
                si = subprocess.STARTUPINFO()
                si.dwFlags |= subprocess.STARTF_USESHOWWINDOW
                si.wShowWindow = 6  # SW_MINIMIZE
                subprocess.Popen(["cmd", "/c", "start", "", "/min",
                                  str(folder / name)], cwd=str(folder),
                                 startupinfo=si,
                                 creationflags=subprocess.CREATE_NEW_CONSOLE)
                self._log("обход поднят: {} (свёрнутым окном)".format(name), "ok")
                return
            except Exception as exc:
                self._log("батник {} не запустился ({})".format(name, exc),
                          "warn")
        prev2 = dict(prev)
        prev2["service"] = (False, False)   # службу уже сняли - не стартовать
        restart_zapret(folder, prev2, self._log)

    def _zapret_best_worker(self):
        folder = None
        prev = {"service": (False, False), "winws_cmd": None}
        prev_strategy = None
        if self._zguard():
            return
        self.zbusy = True
        self._zstate_push(note="подбор лучшего варианта…", busy=True)
        try:
            if not self.admin:
                self._log("нужны права администратора - перезапустите "
                          "программу и примите запрос UAC", "err")
                return
            folder = self._resolve_zapret_folder()
            if not folder:
                self._log("запрет: папка не настроена - сначала кнопка "
                          "«Папка…»", "err")
                return
            if not (Path(folder) / "utils" / "test zapret.ps1").is_file():
                self._log("в этом релизе запрета нет utils\\test zapret.ps1 - "
                          "обновите запрет (кнопка «Обновить запрет») и "
                          "попробуйте снова", "err")
                return
            prev = {"service": zapret_service_state(),
                    "winws_cmd": (winws_commandlines() or [None])[0]}
            prev_strategy = zapret_current_strategy()
            # 1) снять службу и winws: родной тест отказывается работать,
            #    пока стоит служба zapret
            self._log("шаг 1/4: снимаю службу и winws (родной тест требует "
                      "их отсутствия)...", "sys")
            service_bat_piped(folder, ["2", "s0", "0", "0"], timeout=240)
            if zapret_service_state()[0]:
                try:
                    subprocess.run(["sc", "stop", ZAPRET_SERVICE],
                                   capture_output=True, timeout=20)
                    subprocess.run(["sc", "delete", ZAPRET_SERVICE],
                                   capture_output=True, timeout=20)
                except Exception:
                    pass
                time.sleep(3)
            if zapret_service_state()[0]:
                self._log("не смог убрать службу zapret - подбор прерван. "
                          "Уберите службу сами: service.bat -> 2 (Remove "
                          "Services) и повторите", "err")
                return
            stop_zapret(self._log)
            self._log("службы нет, winws закрыт", "ok")
            # 2) РОДНОЙ тест (то же, что service.bat -> Run Tests -> 1 -> 1)
            self._log("шаг 2/4: запускаю РОДНОЙ тест запрета (Standard tests "
                      "-> All configs)...", "sys")
            self._log("откроется отдельное окно теста - НЕ ЗАКРЫВАЙТЕ его: "
                      "тест идёт 5-20 минут (все general-варианты по "
                      "очереди)", "warn")
            proc, before = zapret_native_test_start(folder, self._log)
            if proc is None:
                return
            best = zapret_native_test_wait(proc, folder, before, self._log)
            zapret_test_ipset_restore(folder)
            if not best:
                self._log("родной тест не выдал «Best strategy» (окно "
                          "закрыли или тест прервался) - возвращаю запрет "
                          "как был", "err")
                self._zapret_best_restore(folder, prev, prev_strategy)
                return
            self._log("запрет сам выбрал лучший вариант: {}".format(best), "ok")
            # 3-4) служба через РОДНОЙ service.bat
            self._log("шаг 3/4: ставлю выбранный вариант службой через "
                      "РОДНОЙ service.bat...", "sys")
            if zapret_install_service(folder, best, self._log):
                self._log("шаг 4/4 ГОТОВО: служба zapret работает на лучшем "
                          "варианте «{}» (CurrentStrategy)".format(best), "ok")
                self._log("проверьте Discord/YouTube/Spotify; если что-то не "
                          "открылось - запустите подбор ещё раз или "
                          "service.bat -> 1 и номер вручную", "sys")
            else:
                self._log("service.bat не поставил службу - поднимаю "
                          "выбранный вариант «{}» свёрнутым батником"
                          .format(best), "warn")
                try:
                    subprocess.run(["sc", "stop", ZAPRET_SERVICE],
                                   capture_output=True, timeout=20)
                    time.sleep(2)
                    subprocess.run(["sc", "delete", ZAPRET_SERVICE],
                                   capture_output=True, timeout=20)
                except Exception:
                    pass
                self._zapret_best_restore(folder, prev, prev_strategy,
                                          prefer_bat=best)
        except Exception as exc:
            self._log("запрет: ошибка подбора ({})".format(exc), "err")
            try:
                self._zapret_best_restore(folder, prev, prev_strategy)
            except Exception:
                pass
        finally:
            self.zbusy = False
            self.next_zapret_check_at = time.time() + ZAPRET_CHECK_PERIOD
            self._zstate_push(busy=False)


    def _on_zfolder(self):
        import tkinter.filedialog as fd
        import tkinter.messagebox as mb
        folder = fd.askdirectory(
            title="Папка запрета (где service.bat, general*.bat, bin\\winws.exe)",
            initialdir=str(Path.home() / "Desktop"), mustexist=True)
        if not folder:
            return
        p = Path(folder)
        if looks_like_zapret(p):
            self.settings["zapret_folder"] = str(p)
            save_settings(self.settings)
            self._last_zfolder = str(p)
            self._zfolder_warned = False
            self._log("папка запрета: {}".format(p), "ok")
            self._on_zcheck()
            return
        if not any(p.iterdir()):
            if mb.askyesno(APP_NAME, "Папка пуста:\n{}\n\nСкачать в неё свежий запрет "
                           "Flowseal?".format(p)):
                self.settings["zapret_folder"] = str(p)
                save_settings(self.settings)
                self._last_zfolder = str(p)
                self._on_zforce()
            return
        mb.showwarning(APP_NAME, "В этой папке нет признаков запрета\n"
                       "(service.bat / general*.bat / bin\\winws.exe / "
                       "lists\\list-general.txt).\nВыберите папку самого запрета или "
                       "пустую папку.")



# ----------------------------------------------------------------------------
# Запуск
# ----------------------------------------------------------------------------

def main():
    if request_elevation():
        # запущена повышенная копия — выходим
        return 0
    app = App()
    if "--minimized" in sys.argv:
        app.iconify()
    app.mainloop()
    return 0


if __name__ == "__main__":
    sys.exit(main())
