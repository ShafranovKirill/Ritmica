# Контрольные кадры кабинета · этап 1

[Визуальный отчёт](../README.md) · [ТЗ этапа](../../../../docs/specs/cabinet-ux-spec.md#s01)

25 декабря 2026, 11:13 МСК. Ветка `feat/cabinet-ux`, исходники `80057bc0`. Все 36 кадров получены из одного работающего демо на `127.0.0.1:4000`, без перезапуска. `/health/ready` вернул `ready`. Контейнер запущен 25 декабря в 06:50 МСК, Git SHA сборки в его метаданных отсутствует.

Данные синтетические. Режим Pro, роль владельца. «Ритмика · Движение», локация «Центр», дата журнала и групповых серий 25 декабря. Для заполненного списка персональных серий открыт отдельный кабинет Sorella Space, локация «Центр», 22 декабря. Тема задавалась системным предпочтением в отдельном контексте браузера. Все JPEG имеют исходные размеры 1440×900 или 390×844, проверенные по заголовкам файлов.

## Защищённые экраны

| Экран и состояние | Маршрут и ответственный модуль | Светлая тема | Тёмная тема |
| --- | --- | --- | --- |
| Журнал, весь персонал. Персональный визит в 09:00 и групповое занятие в 16:00 | `/panel/companies/1/locations/1/journal?day=2026-12-25&view=day` · [WorkplaceLive](../../../../lib/ritmica_web/live/journal/workplace_live.ex) | [1440](before/journal-light-1440.jpg) · [390](before/journal-light-390.jpg) | [1440](before/journal-dark-1440.jpg) · [390](before/journal-dark-390.jpg) |
| Общий сайдбар с календарём и разделом расписания. На телефоне открыт поверх журнала | Тот же журнал · [WorkplaceSidebar](../../../../lib/ritmica_web/components/workplace_sidebar.ex), [BranchPanelLive](../../../../lib/ritmica_web/live/branch_panel_live.ex), [SidebarContent](../../../../lib/ritmica_web/components/sidebar_content.ex) | [1440](before/sidebar-light-1440.jpg) · [390](before/sidebar-light-390.jpg) | [1440](before/sidebar-dark-1440.jpg) · [390](before/sidebar-dark-390.jpg) |
| График работы, план на декабрь, все сотрудники | `/panel/companies/1/locations/1/work-schedule?day=2026-12-25` · [WorkScheduleLive](../../../../lib/ritmica_web/live/studio/work_schedule_live.ex) | [1440](before/work-schedule-light-1440.jpg) · [390](before/work-schedule-light-390.jpg) | [1440](before/work-schedule-dark-1440.jpg) · [390](before/work-schedule-dark-390.jpg) |
| Серии персональных занятий, есть запись клиента и свободное занятие | `/panel/companies/2/locations/1/personal-schedule?day=2026-12-22` · [GroupsLive](../../../../lib/ritmica_web/live/groups/groups_live.ex) | [1440](before/personal-schedule-light-1440.jpg) · [390](before/personal-schedule-light-390.jpg) | [1440](before/personal-schedule-dark-1440.jpg) · [390](before/personal-schedule-dark-390.jpg) |
| Серии групповых занятий, одна серия на 14 занятий | `/panel/companies/1/locations/1/groups?day=2026-12-25` · [GroupsLive](../../../../lib/ritmica_web/live/groups/groups_live.ex) | [1440](before/group-schedule-light-1440.jpg) · [390](before/group-schedule-light-390.jpg) | [1440](before/group-schedule-dark-1440.jpg) · [390](before/group-schedule-dark-390.jpg) |
| Сохранённая «Персональная консультация», статус «Ожидается», вкладка «Визит» | Из журнала → `/panel/companies/1/visits/15?day=2026-12-25&view=day` · [WorkplaceLive](../../../../lib/ritmica_web/live/journal/workplace_live.ex), [VisitSheet](../../../../lib/ritmica_web/live/journal/visit_sheet.ex) | [1440](before/visit-light-1440.jpg) · [390](before/visit-light-390.jpg) | [1440](before/visit-dark-1440.jpg) · [390](before/visit-dark-390.jpg) |
| Карточка услуги «Пилатес на реформере», вкладка «Информация» | `/panel/companies/1/settings/services?branch=1&service_info=1` · [StudioLive](../../../../lib/ritmica_web/live/studio/studio_live.ex), [EntityDrawer](../../../../lib/ritmica_web/components/entity_drawer.ex), [DetailPanel](../../../../lib/ritmica_web/components/detail_panel.ex) | [1440](before/service-drawer-light-1440.jpg) · [390](before/service-drawer-light-390.jpg) | [1440](before/service-drawer-dark-1440.jpg) · [390](before/service-drawer-dark-390.jpg) |

| Журнал, 1440×900 | Сохранённый визит, 390×844 |
| --- | --- |
| [![Журнал с персональным визитом и группой](before/journal-light-1440.jpg)](before/journal-light-1440.jpg) | [![Карточка сохранённого визита](before/visit-light-390.jpg)](before/visit-light-390.jpg) |

## Сверка с исходной галереей

| Экран | Совпадение маршрута и видимого состояния | Светлая тема | Тёмная тема |
| --- | --- | --- | --- |
| [Изначальные настройки онлайн-записи](../before/booking-light-1440.jpg) | `/panel/companies/1/settings/online-booking?branch=1`, вкладка «Страница». Видны включённая запись и ожидание подтверждения поддомена. [LocationBookingLive](../../../../lib/ritmica_web/live/publication/location_booking_live.ex) | [1440](before/booking-light-1440.jpg) · [390](before/booking-light-390.jpg) | [1440](before/booking-dark-1440.jpg) · [390](before/booking-dark-390.jpg) |
| [Изначальные настройки уведомлений](../before/events-light-1440.jpg) | `/panel/companies/1/settings/notifications?branch=1`, вкладка «Каналы и события». Правила общие для локаций. Push, SMS и Email недоступны. [OperationsLive](../../../../lib/ritmica_web/live/operations/operations_live.ex) | [1440](before/events-light-1440.jpg) · [390](before/events-light-390.jpg) | [1440](before/events-dark-1440.jpg) · [390](before/events-dark-390.jpg) |
| [Изначальная карточка услуги](../before/service-drawer-light-1440.jpg) | Та же услуга, сводка, действия и вкладки. Справа на широком экране, на всю ширину телефона. | [1440](before/service-drawer-light-1440.jpg) · [390](before/service-drawer-light-390.jpg) | [1440](before/service-drawer-dark-1440.jpg) · [390](before/service-drawer-dark-390.jpg) |

## Проверки

- Скрипт съёмки вне репозитория использовал Chrome и `playwright-core` из `test/browser`. Встроенный браузер в сессии недоступен. Во всех четырёх сочетаниях ширины и темы проверены ответы маршрутов, загрузка LiveView, обе записи журнала, статус визита, название услуги и отсутствие ошибок JavaScript страницы. Кадры дополнительно просмотрены.
- Из журнала открыта существующая запись. Escape возвращает в журнал. Карточка услуги открыта по ссылке из списка. Escape закрывает её и возвращает фокус на эту ссылку. На 390 px основной сайдбар открывается кнопкой шапки и закрывается по Escape.
- Визуальная сверка относится к указанным маршрутам и состояниям. Приложение и данные демо не изменялись. Снимки относятся к исходному состоянию. После внедрения соответствующих экранов нужны новые снимки. Полные автотесты и проверка прав всех ролей на этапе проектирования не выполнялись.
