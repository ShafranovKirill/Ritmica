defmodule RitmicaWeb.NavigationItems do
  @moduledoc "Общие подписи и значки навигации. Порядок, доступ и адреса задаёт раздел."
  use Gettext, backend: Ritmica.Gettext

  @items %{
    "master" => {gettext_noop("Мастер"), "building-2"},
    "my_location" => {gettext_noop("Моя локация"), "building-2"},
    "team" => {gettext_noop("Команда"), "users-round"},
    "administration" => {gettext_noop("Служебное"), "clipboard-list"},
    "schedule_group" => {gettext_noop("Расписание"), "calendar-days"},
    "network_certificates" => {gettext_noop("Общие сертификаты"), "gift"},
    "network_passes" => {gettext_noop("Общие абонементы"), "credit-card"},
    "network_promotions" => {gettext_noop("Общие акции"), "megaphone"},
    "journal" => {gettext_noop("Журнал записей"), "calendar-days"},
    "groups" => {gettext_noop("Групповые занятия"), "users-round"},
    "personal_schedule" => {gettext_noop("Персональные занятия"), "book-user"},
    "work_schedule" => {gettext_noop("График работы"), "clock"},
    "schedule" => {gettext_noop("Расписание"), "calendar-range"},
    "plan" => {gettext_noop("План"), "calendar-range"},
    "actual" => {gettext_noop("Факт"), "list-checks"},
    "records" => {gettext_noop("Записи"), "calendar-days"},
    "windows" => {gettext_noop("Окна"), "clock"},
    "clients" => {gettext_noop("Клиенты"), "book-user"},
    "client_list" => {gettext_noop("Клиентская база"), "book-user"},
    "categories" => {gettext_noop("Категории"), "layers"},
    "customer_categories" => {gettext_noop("Категории клиентов"), "layers"},
    "services" => {gettext_noop("Услуги"), "clipboard-list"},
    "notifications" => {gettext_noop("Уведомления"), "megaphone"},
    "segments" => {gettext_noop("Сегменты"), "users-round"},
    "funnel" => {gettext_noop("Воронка"), "chart-no-axes-column-increasing"},
    "campaigns" => {gettext_noop("Кампании"), "megaphone"},
    "loyalty" => {gettext_noop("Персональные скидки"), "credit-card"},
    "bonuses" => {gettext_noop("Бонусы клиентов"), "gift"},
    "branch_promotions" => {gettext_noop("Акции"), "megaphone"},
    "passes" => {gettext_noop("Абонементы"), "credit-card"},
    "certificates" => {gettext_noop("Сертификаты"), "gift"},
    "payments" => {gettext_noop("Финансовые операции"), "wallet"},
    "cash" => {gettext_noop("Счета и кассы"), "calculator"},
    "receipts" => {gettext_noop("Чеки"), "clipboard-list"},
    "checkout" => {gettext_noop("Приём оплаты"), "credit-card"},
    "day_overview" => {gettext_noop("Обзор дня"), "layout-dashboard"},
    "branch_report" => {gettext_noop("Отчёт по локации"), "chart-no-axes-column-increasing"},
    "personal_stats" => {gettext_noop("Моя статистика"), "book-user"},
    "publication" => {gettext_noop("Онлайн-запись"), "calendar-days"},
    "channel_site" => {gettext_noop("Сайт"), "globe"},
    "channel_app" => {gettext_noop("Приложение"), "monitor"},
    "sources" => {gettext_noop("Источники и расходы"), "wallet"},
    "conversions" => {gettext_noop("Конверсии"), "chart-no-axes-column-increasing"},
    "network_report" => {gettext_noop("Сводная аналитика"), "chart-no-axes-column-increasing"},
    "network_customers" => {gettext_noop("Клиенты"), "book-user"},
    "network_records" => {gettext_noop("Реестр записей"), "clipboard-list"},
    "network_services" => {gettext_noop("Общие услуги"), "clipboard-list"},
    "network_service_categories" => {gettext_noop("Общие категории"), "layers"},
    "summary" => {gettext_noop("Сводка"), "layout-dashboard"},
    "network_analytics" =>
      {gettext_noop("Аналитика компании"), "chart-no-axes-column-increasing"},
    "staff_analytics" => {gettext_noop("Сотрудники"), "users-round"},
    "network_profile" => {gettext_noop("Профиль компании"), "building-2"},
    "network_branches" => {gettext_noop("Локации"), "map-pin"},
    "network_team" => {gettext_noop("Сотрудники"), "users-round"},
    "network_roles" => {gettext_noop("Роли и права доступа"), "settings-2"},
    "branches" => {gettext_noop("Настройки локации"), "map-pin"},
    "master_settings" => {gettext_noop("Настройки мастера"), "book-user"},
    "spaces" => {gettext_noop("Пространства"), "layers"},
    "booking_settings" => {gettext_noop("Страница"), "monitor"},
    "online_availability" => {gettext_noop("Правила записи и отмены"), "calendar-days"},
    "languages" => {gettext_noop("Языки"), "globe"},
    "notification_rules" => {gettext_noop("Каналы и события"), "settings-2"},
    "campaign_channels" => {gettext_noop("Маркетинговые рассылки"), "megaphone"},
    "pass_types" => {gettext_noop("Виды абонементов"), "credit-card"},
    "certificate_types" => {gettext_noop("Виды сертификатов"), "gift"},
    "stores" => {gettext_noop("Касса и платежи"), "wallet"},
    "prepayment" => {gettext_noop("Предоплата услуг"), "credit-card"},
    "network_payments" => {gettext_noop("Правила возвратов"), "refresh-cw"},
    "connections" => {gettext_noop("Рекламные подключения"), "plug"},
    "audit" => {gettext_noop("История изменений"), "clock"},
    "info" => {gettext_noop("Информация"), "book-user"},
    "notes" => {gettext_noop("Заметки"), "pencil"},
    "personnel" => {gettext_noop("Доп. информация"), "clipboard-list"},
    "visits" => {gettext_noop("Записи"), "calendar-days"},
    "page" => {gettext_noop("Страница записи"), "calendar-days"},
    "scenario" => {gettext_noop("Сценарий"), "layers"},
    "fields" => {gettext_noop("Поля и согласия"), "list-checks"},
    "login" => {gettext_noop("Способы входа"), "book-user"},
    "theme" => {gettext_noop("Оформление"), "image"},
    "layout" => {gettext_noop("Макет сайта"), "layout-dashboard"},
    "links" => {gettext_noop("Ссылки и встраивание"), "plug"},
    "preview" => {gettext_noop("Предпросмотр"), "eye"},
    "address" => {gettext_noop("Адрес и публикация"), "globe"},
    "profile" => {gettext_noop("Основные данные"), "building-2"},
    "owners" => {gettext_noop("Владельцы"), "users-round"},
    "blocks" => {gettext_noop("Модули"), "layers"},
    "site" => {gettext_noop("Сайт и запись"), "globe"},
    "organizations" => {gettext_noop("Компании"), "building-2"},
    "counterparties" => {gettext_noop("Контрагенты"), "book-user"},
    "integrations" => {gettext_noop("Интеграции"), "plug"},
    "entry" => {gettext_noop("Панель управления"), "layout-dashboard"},
    "settings_index" => {gettext_noop("Настройки"), "settings"},
    "company" => {gettext_noop("Компания"), "building-2"},
    "analytics" => {gettext_noop("Аналитика"), "chart-no-axes-column-increasing"},
    "promotion" => {gettext_noop("Продвижение"), "megaphone"},
    "finance" => {gettext_noop("Финансы"), "wallet"},
    "benefits" => {gettext_noop("Лояльность"), "gift"}
  }

  @sprite_path Path.expand("../../../priv/static/vendor/lucide.svg", __DIR__)
  @external_resource @sprite_path
  @sprite File.read!(@sprite_path)
  for {key, {_message, icon}} <- @items do
    unless String.contains?(@sprite, ~s(<symbol id="#{icon}")) do
      raise "Missing navigation icon #{icon} for #{key}"
    end
  end

  def keys, do: Map.keys(@items)

  def label(key) do
    {message, _} = Map.fetch!(@items, to_string(key))
    Gettext.gettext(Ritmica.Gettext, message)
  end

  def icon(key), do: elem(Map.fetch!(@items, to_string(key)), 1)
  def labels(keys), do: Enum.map(keys, &{&1, label(&1)})
  def group(key, links), do: {icon(key), label(key), links}
end
