# Yandex Cloud Postbox — транзакционная почта

[Все интеграции](../README.md)

Справочник Ritmica. Сверено с исходниками и официальной документацией 19 декабря 2026 года. SMTP-адаптер, локальная очередь доставки и входной маршрут для отчётов реализованы. Фактическое состояние облака, домена и пересыльщика событий нужно проверять при подключении.

Postbox принимает письма для отправки. Ritmica владеет одноразовыми кодами и ссылками, их сроком действия, согласием на сервисные сообщения и состоянием доставки. Шаблоны писем, включая приглашения, подтверждение email, вход, восстановление и уведомления о визите и возврате, формируются в Ritmica.

## 1. Настройка адреса и аккаунта

1. В консоли Yandex Cloud выбрать каталог облака с активным платёжным аккаунтом.
2. Создать сервисный аккаунт с ролью `postbox.sender` в каталоге отправителя.
3. Для SMTP создать **API-ключ** с областью `yc.postbox.send`. Сохранить идентификатор ключа и секрет в защищённом окружении. Для AWS-совместимого API применяется другой тип реквизитов (статический ключ), в текущем адаптере он не используется.
4. В Postbox создать адрес отправителя для домена `mail.ritmica.pro` в том же каталоге, выбрать Easy DKIM.
5. Добавить в DNS две CNAME-записи с именами и значениями из карточки Postbox. Дождаться успешной проверки владения доменом. При использовании REG.RU проверить, как его редактор зоны дополняет имя записи суффиксом домена.
6. Дополнить SPF и DMARC, учитывая существующие записи. Проверить отправку и отчёты на симуляторе.

### DNS

| Имя в полном виде | Тип | Значение |
| --- | --- | --- |
| Два имени селекторов под `_domainkey.mail.ritmica.pro` | CNAME | Точные значения из консоли Postbox, разные для каждого адреса |
| `mail.ritmica.pro` | TXT (SPF) | `v=spf1 include:spf.postbox.yandexcloud.net ~all`, если отсутствуют другие отправители |
| `_dmarc.mail.ritmica.pro` | TXT (DMARC) | `v=DMARC1;p=none` для начального мониторинга, если политика ещё не задана |

Если уже есть SPF-запись, объединить разрешённые механизмы в одной записи. Две записи SPF на одном имени приводят к ошибке проверки. При существующей DMARC-политике не заменять её шаблоном автоматически. Easy DKIM использует две записи для автоматической смены ключа; оставлять обе, даже если TXT по одному селектору сейчас не резолвится.

Для диагностики используйте `dig +short TXT mail.ritmica.pro`, `dig +short TXT _dmarc.mail.ritmica.pro`, `dig +short CNAME "$DKIM_SELECTOR_FQDN"`. После обновления DNS проверить статус в кабинете и фактическую подпись на полученном письме.

## 2. Секреты и настройки Ritmica

| Переменная | Назначение |
| --- | --- |
| `POSTBOX_SMTP_USERNAME` | ID API-ключа |
| `POSTBOX_SMTP_PASSWORD` | Секретная часть этого ключа |
| `RITMICA_EMAIL_SECRET` | Случайные данные длиной от 32 байт для защиты кодов, подписания Message-ID и шифрования конвертов. Значение одинаково на экземплярах одной среды и отдельно для каждой среды |
| `RITMICA_STAFF_INVITATION_URL` | Разрешённый HTTPS-адрес принятия приглашения, к которому добавляется одноразовый токен |
| `RITMICA_POSTBOX_REPORT_TOKEN` | Секрет для доверенного пересыльщика от 32 байт |
| `RITMICA_POSTBOX_IDENTITY_ID` | ID адреса Postbox (identity) для сверки отчётов |

Смена `RITMICA_EMAIL_SECRET` аннулирует ожидающие коды, конверты и привязку старых отчётов. Ротация API-ключа отправки — отдельная операция, не требующая смены этого секрета.

Отправитель `Ritmica <no-reply@mail.ritmica.pro>` задан в Elixir-адаптере. Наличие реквизитов и секретов делает транспорт доступным для приложения, а доставку нужно проверять на симуляторе и реальном почтовом ящике. Включение правила email для события и согласие клиента на сервисный адрес отдельны. Подробные маршруты входа и выбора адреса приведены в [операционной документации](../../operations/email-operations.md).

## 3. SMTP

| Настройка | Значение |
| --- | --- |
| Хост | `postbox.cloud.yandex.net` |
| Порт Ritmica | 465, TLS с момента подключения (SMTPS) |
| Альтернативный порт для почтового клиента | 587 (STARTTLS) |
| TLS | 1.2/1.3, с проверкой сертификата и имени |
| Аутентификация Ritmica | AUTH PLAIN внутри TLS |
| Формат сообщения | MIME multipart/alternative, текст и HTML с UTF-8 |

Пример обмена с SMTP-сервером.

```text
S: 220 ...
C: EHLO mail.ritmica.pro
S: 250 ...
C: AUTH PLAIN <base64(NUL + key_id + NUL + secret)>
S: 235 ...
C: MAIL FROM:<no-reply@mail.ritmica.pro>
S: 250 ...
C: RCPT TO:<success@simulator.pstbx.ru>
S: 250 ...
C: DATA
S: 354 ...
C: From: Ritmica <no-reply@mail.ritmica.pro>
C: To: <success@simulator.pstbx.ru>
C: Subject: Ritmica test
C:
C: Transport check
C: .
S: 250 Ok <provider_message_id>
```

Команды и заголовки разделены CRLF. Текущий адаптер также принимает код 251 на RCPT, формирует MIME и собственный Message-ID с подписью, ограничивает время каждой операции пятью секундами.

Проверка TLS без отправки письма:

```bash
openssl s_client -connect postbox.cloud.yandex.net:465 \
  -servername postbox.cloud.yandex.net \
  -verify_hostname postbox.cloud.yandex.net -verify_return_error
```

Пример теста отправки через curl с TLS и адресом симулятора (согласовать расход квоты и возможную тарификацию). Сохранить тестовое письмо в файл с обычными MIME-заголовками, не использовать реальные пользовательские данные.

```bash
printf 'From: Ritmica <no-reply@mail.ritmica.pro>\r\nTo: success@simulator.pstbx.ru\r\nSubject: Ritmica transport test\r\n\r\nTransport check\r\n' > test-message.eml
curl --silent --show-error --ssl-reqd \
  --user "$POSTBOX_SMTP_USERNAME:$POSTBOX_SMTP_PASSWORD" \
  --mail-from no-reply@mail.ritmica.pro \
  --mail-rcpt success@simulator.pstbx.ru \
  --upload-file test-message.eml smtps://postbox.cloud.yandex.net:465
```

Этот тест проверяет транспорт. Для проверки обработки отчётов Ritmica надо отправить письмо из самого приложения: у него должен быть локальный идентификатор доставки и подлинный подписанный Message-ID.

### Обработка результатов в Ritmica

| Ответ SMTP / сбой | Результат адаптера |
| --- | --- |
| 250 после DATA | `{:accepted, provider_id}`, ID может отсутствовать, если текст ответа не подходит формату парсера |
| Явный ответ 4xx | `:temporary`, ограниченные повторные попытки |
| Явный 5xx | `:failed` |
| Ошибка установления TLS | `:unavailable` |
| Потеря ответа после начала передачи тела | `:unknown`, нужна сверка |
| Отсутствуют корректные секреты или адрес конверта | `:unavailable` |

TCP-сбой или неверный ответ до передачи тела в уже открытой SMTP-сессии может классифицироваться как `:failed`. Запись `accepted` означает принятие в Postbox. Для `delivered` нужен отдельный отчёт. После неоднозначной отправки не повторять письмо автоматически, поскольку первоначальная попытка могла быть принята.

## 4. Отчёты и сверка

Postbox записывает события в Yandex Data Streams. Для Ritmica предусмотрен доверенный пересыльщик. Он принимает данные из потока, передаёт исходный JSON отдельного события без изменения заголовков письма на HTTPS-маршрут приложения. Настройка облачной части требует проверки при пилоте.

- Создать поток Data Streams и настроить конфигурацию Postbox для событий `Delivery` и `Bounce`.
- Связать эту конфигурацию с адресом Postbox по умолчанию, чтобы события приходили для текущих SMTP-писем Ritmica.
- Настроить потребителя потока или Cloud Functions с триггером Data Streams. В его защищённых настройках задать URL приложения и секрет пересыльщика. Код пересылки должен извлечь объект события из оболочки триггера, добавить `Authorization: Bearer <RITMICA_POSTBOX_REPORT_TOKEN>` и доставить запрос в `POST /mail/postbox/events`.
- При HTTP 503 повторить событие с задержкой. При 204 подтвердить обработку. При 404 проверить токен, настройки identity и путь. Не записывать необработанное событие с полными контактами и заголовками в общедоступный журнал.

Пример сокращённого JSON, значения вымышлены. Для успешного теста заменить Message-ID на реальный подписанный идентификатор письма Ritmica.

```json
{
  "eventType": "Delivery",
  "mail": {
    "identityId": "identity-example",
    "messageId": "provider-example-12345",
    "headers": [
      {
        "name": "Message-ID",
        "value": "<org-12-34.0123456789abcdef0123456789abcdef@mail.ritmica.pro>"
      }
    ]
  },
  "delivery": {
    "recipients": ["success@simulator.pstbx.ru"]
  },
  "eventId": "event-example-1"
}
```

Свой `Message-ID` следует искать в массиве `mail.headers`, поскольку `mail.messageId` и `commonHeaders.messageId` содержат ID Postbox. Контроллер Ritmica проверяет bearer, identity, форму и подпись Message-ID, а затем связывает отчёт с локальной записью доставки. Обработка атомарна по записи доставки:

| Событие | Итог |
| --- | --- |
| `Delivery` | `delivered` |
| `Bounce` | `failed` |
| `DeliveryDelay`, `Complaint`, `Open`, `Send` и прочие | Пока игнорируются обработчиком |
| Событие для `pending` или `sending` | 503, повторить позже |
| Повторный отчёт, чужой identity, Message-ID без валидной подписи | Игнорируется с 204 |
| Отсутствие действительного bearer или конфигурации | 404 |

Событие доставки подтверждает приём сервером получателя. Проверять появление в почтовом ящике и работоспособность ссылки следует отдельно. Сведения о проблеме доставки доступны в Postbox (тип bounce, подтип, SMTP-код и диагностика).

## 5. Квоты, стоимость, тестирование

На дату сверки базовые квоты сервиса — 200 писем за скользящие 24 часа, скорость отправки 1 письмо/секунду, 30 МБ на письмо, до 200 получателей в письме. Текущий адаптер Ritmica отправляет одному адресату. По опубликованному тарифу первые 2 000 писем в месяц бесплатны, затем оплата зависит от объёма; принятые для отправки письма учитываются независимо от доставки. При планировании пилота учитывать отдельную стоимость Data Streams и обработчика событий. Повышение квот доступно через Cloud Quota Manager.

| Адрес симулятора | Что проверить |
| --- | --- |
| `success@simulator.pstbx.ru` | Принятие SMTP, затем Delivery |
| `bounce@simulator.pstbx.ru` | Окончательный отказ и Bounce |
| `delay@simulator.pstbx.ru` | Отложенную доставку, отсутствие ложного успеха |
| `suppressed@simulator.pstbx.ru` | Стоп-лист, Bounce с подтипом Suppressed |
| `spam@simulator.pstbx.ru` | Отказ как спам и обработка Bounce |

Допустим адрес с меткой, например `success+ritmica-demo@simulator.pstbx.ru`. Для пилота проверить отправку на согласованные ящики Яндекс, Mail.ru и Gmail, отправителя, DKIM/SPF/DMARC, время и тексты, HTML, ссылку и срок жизни кода. Отдельно проверить потерю SMTP-ответа, неверный bearer, повтор события, событие до окончания SMTP, чужой identity, поддельный Message-ID и отзыв сервисного адреса.

Подходящие локальные проверки с тестовой подменой SMTP — `mix test test/channels/email_challenges_test.exs test/channels/email_concurrency_test.exs test/channels/visit_email_test.exs`. Реальная отправка, DNS и настройка облачных ресурсов при подготовке справочника не выполнялись.

## Источники и код

- [Настройка SMTP-адаптера](../../../lib/ritmica/mail/postbox.ex), [модуль Mail](../../../lib/ritmica/mail.ex), [корреляция Message-ID](../../../lib/ritmica/mail/message_id.ex), [контроллер отчётов](../../../lib/ritmica_web/controllers/mail_controller.ex), [runtime](../../../config/runtime.exs).
- [Эксплуатация email](../../operations/email-operations.md), [ТЗ почты и входа](../../operations/messaging-and-email-login.md).
- [Быстрый старт](https://yandex.cloud/ru/docs/postbox/quickstart), [SMTP и API](https://yandex.cloud/ru/docs/postbox/operations/send-email), [DNS](https://yandex.cloud/ru/docs/postbox/concepts/dns-records).
- [Формат событий](https://yandex.cloud/ru/docs/postbox/concepts/notification), [настройка пересылки через Data Streams и Cloud Functions](https://yandex.cloud/ru/docs/postbox/tutorials/postbox-webhook).
- [Симулятор](https://yandex.cloud/ru/docs/postbox/concepts/mail-simulator), [лимиты](https://yandex.cloud/ru/docs/postbox/concepts/limits), [тарификация](https://yandex.cloud/ru/docs/postbox/pricing).
