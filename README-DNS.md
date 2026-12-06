# Умный DNS на этом ПК — как всё устроено

Документ описывает **фактическое** состояние одной Windows-машины (домашний Wi-Fi, провайдер с фильтрацией DNS) на 06.12.2026.
Всё ниже проверено на живой системе: служба, конфиги, правила, TLS-доступ к exit-серверу.
Читать можно с нуля — предыдущий контекст не нужен.

> **Значения обезличены.** IP-адреса заменены на документационные из RFC 5737 (`203.0.113.0/24`, `192.0.2.0/24`), домашние пути — на переменные окружения и плейсхолдеры (`<репозиторий>`, `<URL списка доменов из gist>`, `<ClientID>`, `<DoT-хост>`). Техническая суть не меняется; реальные значения конкретной установки — в локальной версии документа (`README-DNS.local.md`), в git она не входит.

---

## 1. Что это такое

Схема **не является VPN и не является прокси**. Шифрованного туннеля на ПК нет.

Работают две независимые половины:

1. **Локальный DNS-резолвер** (Acrylic DNS Proxy) слушает `127.0.0.1:53`. На вопрос «какой IP у
   `gemini.google.com`?» он отвечает не настоящим адресом Google, а адресом exit-сервера
   `203.0.113.17`. Для всех остальных доменов он честно переспрашивает провайдерский DNS
   (upstream) и отдаёт настоящий ответ.
2. **Exit-сервер `203.0.113.17`** — прозрачный SNI-прокси на `:443`. Браузер сам приходит к нему
   по TCP и в TLS-приветствии называет имя (`gemini.google.com`). Сервер сверяет имя с **белым
   списком** и, если имя есть, молча переливает байты в настоящий сервис. Сертификат настоящий:
   расшифровки TLS и подмены сертификатов нет.

Что это даёт: сервис, заблокированный по TLS/SNI, открывается, потому что снаружи соединение
выглядит как обычный HTTPS к «своему» IP. Остальной трафик (Яндекс, банки, LAN) идёт напрямую, скорость не страдает.

```
Приложение
   │  DNS-запрос
   ▼
127.0.0.1:53  (Acrylic, служба AcrylicDNSProxySvc)
   ├─ домен есть в AcrylicHosts.txt  → ответ 203.0.113.17 (мгновенно, без сети)
   └─ домена нет                     → запрос к upstream 192.0.2.1 (DNS провайдера)

   │  TCP 443 на полученный IP
   ▼
203.0.113.17:443  (sniproxy, белый список имён)
   ├─ имя в списке  → прозрачный проброс в настоящий сервис (Google/OpenAI/...)
   └─ имени нет     → сброс TLS за ~0,16 с
```

---

## 2. Где что лежит

| Что | Путь | Роль |
|---|---|---|
| **Рабочая установка** | `%LOCALAPPDATA%\AcrylicDNS\` | именно её обслуживает служба |
| Служба | `AcrylicDNSProxySvc` (Automatic, LocalSystem) | запускает `AcrylicService.exe` из папки выше |
| Настройки резолвера | `…\AcrylicConfiguration.ini` | адрес прослушивания, upstream, кэш |
| **Источник правил** | `…\domains.txt` | 32 строки в синтаксисе AdGuard |
| **Живые правила** | `…\AcrylicHosts.txt` | генерируется из `domains.txt`, его читает служба |
| Бэкап исходного DNS | `…\acrylic-backup.json` | для `restore-dns.ps1` (exitIP, upstream, ifIndex) |
| Кэш ответов | `…\AcrylicCache.dat` | переживает перезапуск службы |
| Копия `diagnose.ps1` | `…\diagnose.ps1` | её запускает задача Auto-Switch |
| Копия `update-ip.ps1` | `…\update-ip.ps1` | её запускает задача Auto-Update |
| **Скрипты управления** | `<репозиторий>\` | git-репозиторий, HEAD `ddcc840` |
| ⚠️ Устаревшая копия | `%USERPROFILE%\AcrylicDNS\` | службой **не** используется (там старый upstream), править бессмысленно |

Правило: служба читает файлы **только** из `%LOCALAPPDATA%\AcrylicDNS`, а скрипты лежат в
папке репозитория. Это разные папки, путать нельзя.

---

## 3. Файлы правил

`domains.txt` — синтаксис AdGuard, 32 правила, четыре группы:

* Google / Gemini — 13 (`google.com`, `gemini.google.com`, `generativelanguage.googleapis.com`,
  `googleapis.com`, `aistudio.google.com`, `notebooklm.google`, `deepmind.*`, `gstatic.com`,
  `googleusercontent.com`, `waa-pa.clients6.google.com`, `bard.google.com`, `alkalimeta.google`);
* OpenAI / Anthropic — 8 (`openai.com`, `chatgpt.com`, `oaistatic.com`, `oaiusercontent.com`,
  `sora.com`, `anthropic.com`, `claude.ai`, `claudeusercontent.com`);
* Spotify — 10 (`spotify.com`, `scdn.co`, `spotifycdn.*`, `pscdn.co`, `spoti.fi`, четыре
  `*audio*-ak-spotify-com.akamaized.net`);
* OpenRouter — 1 (`openrouter.ai`).

Формат строки:

```
||gemini.google.com^$dnsrewrite=203.0.113.17
```

Парсер (`install.ps1` / `update-ip.ps1`) — строгий regex `^\|\|(.+?)\^\$dnsrewrite=([0-9.]+)\s*$`.
Строка, не попавшая в шаблон (одна `|`, забытый `$dnsrewrite=`, лишний текст), **молча
игнорируется** — самая частая причина «добавил домен, ничего не изменилось».

Из каждой строки получается строка `AcrylicHosts.txt`:

```
203.0.113.17 >gemini.google.com
```

`>` — wildcard Acrylic: домен **и все его поддомены**. Поэтому `>google.com` тянет весь Google,
а `>openai.com` — `api.openai.com`, `auth.openai.com` и т. д. Обратная сторона: правило широкое,
и всё, что не покрыто серверной таблицей `.*google\.com$`, отвалится.

Сейчас: в `AcrylicHosts.txt` ровно 32 правила, локальный `domains.txt` совпадает с gist (`<URL списка доменов из gist>`) символ в символ.

---

## 4. Настройки резолвера (фактические)

`AcrylicConfiguration.ini`:

* `LocalIPv4BindingAddress=127.0.0.1`, `LocalIPv6BindingAddress=::1`, порт `53` — слушает только
  локально; другие устройства в LAN этот резолвер не видят;
* `PrimaryServerAddress` = `SecondaryServerAddress` = `192.0.2.1`, `Protocol=UDP`, порт `53` —
  это **текущий шлюз провайдера**. Upstream подхватывается от сети и уже менялся: роутер → DNS провайдера → текущий шлюз;
* DoT-режим (`tls://<ClientID>@<DoT-хост>:853`) в конфиге предусмотрен, но
  **не используется**: резолв полностью локальный, exit-сервер нужен только как прокси на 443;
* `GeneratedResponseTimeToLive=300` — подменённые ответы кэшируются на 5 минут;
  `AddressCacheNegativeTime=60` — отрицательные ответы на 1 минуту.

Адреса DNS на адаптерах:

| Адаптер | DNS |
|---|---|
| `Wi-Fi` | `127.0.0.1` |
| `Ethernet` | `127.0.0.1` |
| `TAP-адаптер Outline` | `169.254.113.53` (TAP Outline, установщик его намеренно не трогает) |

---

## 5. Что проверено на живой системе

Резолвинг (06.12.2026):

| Домен | Acrylic (`-Server 127.0.0.1`) | Системный резолвер |
|---|---|---|
| `gemini.google.com` | `203.0.113.17` | `203.0.113.17` |
| `openrouter.ai` | `203.0.113.17` | `203.0.113.17` |
| `claude.ai`, `spotify.com`, `google.com` | `203.0.113.17` | то же |
| `generativelanguage.googleapis.com` | `203.0.113.17` | то же |
| `ya.ru` | настоящий IP (`77.88.44.242`, …) через upstream | то же |
| `i.ytimg.com` | настоящие Google-IP (в списке его нет) | то же |
| `gemini.google.com` AAAA | пусто | пусто |
| `youtube.com` | **пусто** | пусто |

TLS-рукопожатие напрямую к `203.0.113.17:443` (белый список сервера):

| Имя в SNI | Результат |
|---|---|
| `gemini.google.com` | OK, 255 мс |
| `openrouter.ai` | OK, 203 мс |
| `example.com` | сброс, 171 мс |
| `yandex.ru` | сброс, 156 мс |

Отсюда главное правило эксплуатации: **клиентский список не может быть шире серверного**.
Имени нет в таблице сервера — сайт не «ошибку покажет», а просто перестанет открываться.

`youtube.com` через текущий upstream `192.0.2.1` не резолвится вообще (пустой ответ), хотя
публичный `77.88.8.8` отдаёт `64.233.162.136`. Это блокировка DNS провайдера, а не поломка
Acrylic; YouTube смотрится через VPN.

---

## 6. Что включено, а что нет

| Компонент | Состояние |
|---|---|
| Служба `AcrylicDNSProxySvc` | Running, Automatic — работает |
| Подмена DNS для 32 доменов | работает |
| Проброс обычных сайтов напрямую | работает |
| `203.0.113.17:443` | доступен |
| Задача `AcrylicDNS-AutoSwitch` | **включена** (State Ready, `LastTaskResult = 0`) |
| Задача `AcrylicDNS-AutoUpdate` | **включена** (почасово, `LastTaskResult = 0`) |
| `diagnose.ps1`, `update-ip.ps1` в папке установки | есть — именно их запускают задачи |

### Как устроен Auto-Switch

Задача `AcrylicDNS-AutoSwitch` в корне Планировщика:

* **триггер** — событие `EventID=10000` журнала `Microsoft-Windows-NetworkProfile/Operational`
  («сеть подключена»), задержка `PT5S`, то есть запуск через 5 секунд после подключения;
* **действие** — `powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File
  "%LOCALAPPDATA%\AcrylicDNS\diagnose.ps1" -Fix -InstallDir
  "%LOCALAPPDATA%\AcrylicDNS"`;
* **пользователь** — `СИСТЕМА` (`NT AUTHORITY\SYSTEM`, ServiceAccount, RunLevel Highest): работает
  без входа в систему, окна не показывает;
* если всё в порядке, `-Fix` ничего не меняет — прогон на здоровой конфигурации дал
  «ALL CHECKS PASSED» и код `0`.

Проверка и управление:

```powershell
.\autoswitch.ps1 -Status                                   # состояние + расшифровка кода
Start-ScheduledTask -TaskName 'AcrylicDNS-AutoSwitch'      # прогнать принудительно
Get-ScheduledTaskInfo -TaskName 'AcrylicDNS-AutoSwitch'    # LastRunTime / LastTaskResult
.\autoswitch.ps1 -Disable                                  # выключить
```

Важно: из непривилегированной консоли задача **не видна** — `Get-ScheduledTask` отвечает
«не найдено», `schtasks /query` — «Access is denied». Это не признак отсутствия задачи: ACL
разрешает чтение только администраторам.

Ограничение: Auto-Switch лечит только DNS-слой (адрес DNS на адаптере, мёртвый upstream,
остановленную службу). Если лёг сам exit-сервер `203.0.113.17`, задача бессильна — нужен
`update-ip.ps1 -NewIP`.

Вторая задача — `AcrylicDNS-AutoUpdate`: раз в час запускает `update-ip.ps1 -RefreshDomains`
из папки установки, сравнивает список с gist и перезапускает службу **только если правила
изменились** (при совпадении — выход без записи и без рестарта; проверено: `AcrylicHosts.txt`
остался с прежней датой, `LastTaskResult = 0`).

Обратная сторона: она перезаписывает локальный `domains.txt` содержимым gist, поэтому ручные
правки списка переживут только до следующего часа. Выключить: `autoupdate.ps1 -Disable`.

---

## 7. Типовые операции

Все команды — из папки репозитория, PowerShell; скрипты сами запрашивают UAC.

**Диагностика (7 слоёв: служба → адаптер → upstream → подмена → обычные сайты → системный
резолв → доступность 443):**

```powershell
.\diagnose.ps1          # только показать
.\diagnose.ps1 -Fix     # показать и починить
```

**Добавить домен:**

1. добавить строку `||новый.домен^$dnsrewrite=203.0.113.17` **в gist** (сервер подтянет её
   в течение часа через `sync_gist.sh`);
2. дождаться синхронизации сервера — иначе сайт просто перестанет открываться;
3. на ПК выполнить `.\update-ip.ps1 -RefreshDomains` (скачает gist, перегенерирует
   `AcrylicHosts.txt`, перезапустит службу, сбросит DNS-кэш).

Правка локального `domains.txt` работает так же, но до следующего `-RefreshDomains`.

**Сменить exit-IP:** `.\update-ip.ps1 -NewIP 1.2.3.4`
**Сбросить кэш:** `…\PurgeAcrylicCacheData.bat` в папке установки или `Restart-Service AcrylicDNSProxySvc`
**Откат на обычный DNS (Acrylic остаётся установленным):** `.\restore-dns.ps1`
**Полное удаление:** `.\uninstall.ps1` (или `-KeepFiles`)
**Меню на всё:** `.\menu.ps1`

**Проверка за 30 секунд:**

```powershell
Get-Service AcrylicDNSProxySvc
Resolve-DnsName gemini.google.com -Server 127.0.0.1   # ждём 203.0.113.17
Resolve-DnsName ya.ru -Server 127.0.0.1                # ждём настоящий IP
Test-NetConnection 203.0.113.17 -Port 443
```

---

## 8. Грабли

1. **Клиентский список ⊆ серверный.** Домена нет в `sniproxy.conf` сервера — сайт не откроется.
   Проверка простая: имя есть в gist → через час есть и на сервере.
2. **Правка `AcrylicHosts.txt` действует сразу, но затирается** при `-RefreshDomains`.
   Источник истины — `domains.txt`.
3. **Regex строгий.** `|домен^$dnsrewrite=…` (одна палка) или забытый `$dnsrewrite=` = правила нет,
   без предупреждения.
4. **Кэш.** После изменений — рестарт службы и/или `ipconfig /flushdns`, иначе 5 минут старых
   ответов (отрицательные — 1 минута).
5. **`>google.com` — это весь Google.** Одно правило, огромный охват.
6. **TLS-ошибка вместо сайта = имя не в белом списке.** Подмены сертификатов нет, сброс за
   ~0,16 с — это оно.
7. **HTTP/2 coalescing (421).** Браузер может переиспользовать одно соединение к общему IP для
   разных доменов; лечится перезагрузкой страницы, на практике редко.
8. **IPv6 мимо Acrylic.** Глобального IPv6 сейчас нет, `AAAA` для `gemini.google.com` пустой,
   поэтому обхода нет. Появится IPv6-адрес и чужой IPv6-DNS — запросы пойдут мимо резолвера.
9. **Автопилот включён**, но он чинит только DNS-слой; после смены сети подождать ~10 секунд и
   проверить `Get-ScheduledTaskInfo -TaskName 'AcrylicDNS-AutoSwitch'` (нужен админ).
10. **Не редактировать `%USERPROFILE%\AcrylicDNS`** — служба эту папку не читает.
11. **`127.0.0.1` — только для этого ПК.** Bind локальный, соседние устройства резолвер не видят.

---

## 9. Серверная половина

`203.0.113.17` — Ubuntu 22.04, проект в `/root/smart-dns/`:

* `docker-compose.yml` — контейнеры `smart-dns-adguard` (порты 53/tcp+udp, 853, панель 3000) и
  `smart-dns-sniproxy` (443/tcp, привязан к внешнему IP);
* `ag-conf/AdGuardHome.yaml` — upstream `https://dns10.quad9.net/dns-query`, белый список
  клиентов по ClientID, фильтр-лист = тот же gist;
* `sniproxy.conf` — таблица `https_hosts` с регулярками вида `.*google\.com$ *`;
* `sync_gist.sh` — cron `0 * * * *`: тянет gist, конвертирует `||домен^$dnsrewrite` в
  `.*домен$ *`, перезапускает контейнер sniproxy.

Для работы клиента из всего перечисленного критичен **только sniproxy на 443**. Серверный
AdGuard Home нужен был для старой схемы с DoT-резолвом; сейчас резолв локальный, и без него
схема работает.

---

## 10. Чек-лист «всё сломалось»

1. `Get-Service AcrylicDNSProxySvc` → не Running? `Start-Service AcrylicDNSProxySvc`.
2. `Get-DnsClientServerAddress -AddressFamily IPv4` → активный адаптер не `127.0.0.1`?
   Подождать 10 секунд (сработает Auto-Switch) или выполнить `.\diagnose.ps1 -Fix` вручную.
3. `Resolve-DnsName ya.ru -Server 127.0.0.1` → пусто? Upstream недоступен: `-Fix` переключит его
   на шлюз или `77.88.8.8`.
4. `Resolve-DnsName gemini.google.com -Server 127.0.0.1` → не `203.0.113.17`? Пропали правила:
   `.\update-ip.ps1 -RefreshDomains`.
5. `Test-NetConnection 203.0.113.17 -Port 443` → False? Exit-сервер лёг или заблокирован;
   нужен новый IP (`update-ip.ps1 -NewIP`).
6. Всё зелёное, а сайт не открывается → имени нет в белом списке сервера, либо браузер держит
   старое соединение (жёсткая перезагрузка / новый профиль).
