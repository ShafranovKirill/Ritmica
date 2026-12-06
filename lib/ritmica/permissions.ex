defmodule Ritmica.Permissions do
  @moduledoc "Staff capabilities within an organization's role and branch scope."

  use Gettext, backend: Ritmica.Gettext

  @features [
    edit_branch: gettext_noop("Изменять настройки филиала"),
    network_catalog:
      gettext_noop("Управлять общим каталогом услуг при назначении на всю организацию"),
    catalog: gettext_noop("Каталог и сотрудники филиала"),
    customers: gettext_noop("Просматривать клиентов"),
    create_customer: gettext_noop("Создавать клиентов"),
    edit_customer: gettext_noop("Редактировать клиентов"),
    consent: gettext_noop("Регистрировать согласия клиентов"),
    notes: gettext_noop("Просматривать заметки"),
    write_notes: gettext_noop("Добавлять заметки"),
    visit_comment: gettext_noop("Изменять комментарий к записи"),
    journal: gettext_noop("Журнал и карточки визитов"),
    book: gettext_noop("Создание записей"),
    reschedule: gettext_noop("Перенос записей"),
    transition: gettext_noop("Изменение статуса записи"),
    calendar: gettext_noop("Экспорт календаря"),
    schedule: gettext_noop("Рабочий график и доступное время"),
    groups: gettext_noop("Просматривать групповые занятия"),
    edit_groups: gettext_noop("Настраивать групповые занятия"),
    edit_schedule: gettext_noop("Изменять график работы"),
    attendance: gettext_noop("Посещаемость занятий"),
    bulk: gettext_noop("Снятие смен"),
    waitlist: gettext_noop("Лист ожидания и освободившиеся места"),
    finance: gettext_noop("Платежи, абонементы и сертификаты"),
    crm: gettext_noop("CRM"),
    reports: gettext_noop("Отчёты"),
    exchange: gettext_noop("Обмен данными"),
    notifications: gettext_noop("Служебные уведомления"),
    publication: gettext_noop("Онлайн-запись")
  ]
  @flags [
    view_contacts: gettext_noop("Просматривать контакты"),
    manage_notifications: gettext_noop("Настраивать служебные уведомления"),
    refund_payments: gettext_noop("Оформлять ручные возвраты"),
    cancel_in_bulk: gettext_noop("Снимать занятые смены и отменять занятия целиком")
  ]
  @keys Keyword.keys(@features)
  @admin_features [
    :network_catalog,
    :edit_branch,
    :create_customer,
    :edit_customer,
    :bulk,
    :waitlist,
    :reports,
    :exchange,
    :notifications
  ]
  @groups [
    {gettext_noop("Запись и журнал"),
     ~w(journal book reschedule transition visit_comment waitlist publication)a},
    {gettext_noop("Клиенты и CRM"),
     ~w(customers create_customer edit_customer view_contacts consent notes write_notes crm)a},
    {gettext_noop("Расписание и занятия"),
     ~w(schedule edit_schedule groups edit_groups attendance bulk cancel_in_bulk calendar)a},
    {gettext_noop("Филиалы и каталог"), ~w(catalog network_catalog edit_branch)a},
    {gettext_noop("Финансы"), ~w(finance refund_payments)a},
    {gettext_noop("Уведомления"), ~w(notifications manage_notifications)a},
    {gettext_noop("Отчёты и обмен данными"), ~w(reports exchange)a}
  ]
  @editable_roles [:admin, :reception, :performer]
  @reception_grants ~w(journal book reschedule transition visit_comment waitlist publication customers create_customer edit_customer view_contacts consent notes write_notes catalog schedule groups attendance)a

  def editable_roles, do: @editable_roles
  def profile(%{role_profile: :reception}), do: :reception
  def profile(%{role: role}), do: role
  def base_role(:reception), do: :admin
  def base_role(role), do: role
  def stored_profile(:reception), do: :reception
  def stored_profile(_), do: nil

  def groups(role) do
    labels = features(role) ++ flags(role)

    for {title, keys} <- @groups,
        items =
          for(key <- keys, Keyword.has_key?(labels, key), do: {key, Keyword.fetch!(labels, key)}),
        items != [],
        do: {title, items}
  end

  def features(:performer), do: Keyword.drop(@features, @admin_features)
  def features(role) when role in [:admin, :reception], do: @features

  def default?(:reception, key), do: key in @reception_grants

  def default?(role, key),
    do: Keyword.has_key?(features(role), key) and key not in [:network_catalog, :edit_branch]

  def checked?(role, policies, key),
    do: Map.get(Map.get(policies, to_string(role), %{}), to_string(key), default?(role, key))

  def available?(member, key), do: allowed?(member, Map.get(member, :role_policies, %{}), key)
  def flags(role) when role in [:admin, :reception], do: @flags
  def flags(:performer), do: Keyword.take(@flags, [:view_contacts])
  def flags(_), do: []

  def allowed?(%{role: role}, _, :member), do: role in [:owner, :admin, :performer]
  def allowed?(%{role: role}, _, :manage), do: role == :owner
  def allowed?(%{role: :owner}, _, key), do: key in @keys

  def allowed?(%{role: :performer}, _, key) when key in @admin_features, do: false

  def allowed?(%{role: :admin, all_branches: true} = member, policies, :network_catalog),
    do: checked?(profile(member), policies, :network_catalog)

  def allowed?(_, _, :network_catalog), do: false

  def allowed?(%{role: role} = member, policies, key)
      when role in [:admin, :performer] and key in @keys do
    checked?(profile(member), policies, key)
  end

  def allowed?(_, _, _), do: false

  def apply_flags(member, policies) do
    role = profile(member)
    policy = Map.get(policies, to_string(role), %{})

    Enum.reduce(flags(member.role), member, fn {key, _}, acc ->
      if Map.has_key?(acc, key) and (role == :reception or Map.has_key?(policy, to_string(key))),
        do: Map.put(acc, key, checked?(role, policies, key)),
        else: acc
    end)
  end

  def valid?(role, policy) when role in @editable_roles and is_map(policy) do
    keys = Enum.map(features(role) ++ flags(role), fn {key, _} -> to_string(key) end)
    Enum.all?(policy, fn {key, value} -> key in keys and is_boolean(value) end)
  end

  def valid?(_, _), do: false
end
