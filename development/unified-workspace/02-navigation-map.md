# Переходы единого кабинета

Пути относительно `/admin/organizations/:org`. Параметр branch задаёт рабочий филиал, location и branches — только фильтры. Ключи избранного сохраняются и разрешаются заново по текущим правам.

| Прежний адрес | Ключ | Вход |
| --- | --- | --- |
| settings, network/settings | settings_index | Настройки |
| settings/branches | branches | Мой филиал, четыре раздела формы |
| network/settings/profile, network/branches | network_profile, network_branches | Организация в настройках |
| settings/team, network/team, network/team/roles | network_team, network_roles | Команда |
| settings/rules, online-booking/availability | publication (редактор записи отдельно) | Онлайн-запись в настройках |
| network/settings/payments, network/payments | stores, network_payments | Финансы в настройках |
| network/advertising/connections, аудит | connections, audit | Интеграции, Служебное |
| network/overview, network/analytics/network, network/analytics/staff | network_report, network_analytics, staff_analytics | Организация → Сводная аналитика |
| network/customers, network/customer-history, network/records | network_customers, network_records | Организация → Клиенты, Реестр записей |
| network/services, network/services/categories | network_services, network_service_categories | Услуги и категории филиала после переноса, прежний вход для несовместимых данных и старого права каталога |
| network/loyalty/promotions, network/loyalty/certificate, network/loyalty/pass | network_promotions, network_certificates, network_passes | Акции и типы продуктов в рабочих списках филиала |
| network/advertising/sources, network/advertising/conversions, онлайн-запись, network/channels/* | sources, conversions, publication, channel_site, channel_app | Продвижение |
| reports/*, network/payroll_rules | прежние ключи расчётов | Прямые ссылки и сохранённое избранное |
