defmodule RitmicaWeb.JournalEntryFields do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  alias Ritmica.Organizations.BranchTime, as: Calendar

  def request(ctx, form) do
    with {:ok, day} <- date(form["day"]),
         {:ok, time} <- time(form["time"]),
         {:ok, staff} <- positive_id(form["performer"]),
         {:ok, service} <- service_id(ctx, form),
         {:ok, start} <- resolve_start(day, time, ctx.branch, form["offset"]) do
      {:ok,
       %{
         branch_id: ctx.branch.id,
         performer_id: staff,
         service_id: service,
         starts_at: start,
         space_id: space_id(form["space_id"]),
         admin_space_required: true,
         comment: if(ctx.visit, do: ctx.visit.comment, else: form["comment"])
       }}
    end
  end

  def space_id(value) do
    case positive_id(value) do
      {:ok, id} -> id
      _ -> nil
    end
  end

  def resolve_start(day, time, branch, offset) do
    case Calendar.local_times(day, time, branch) do
      [start] ->
        {:ok, start}

      [_, _] = starts ->
        case Enum.find(starts, &(DateTime.to_iso8601(&1) == offset)) do
          nil -> {:error, :ambiguous_time}
          start -> {:ok, start}
        end

      [] ->
        {:error, :missing_time}
    end
  end

  def people(%{organization: %{role: :performer}, visit: %{performer: person}}), do: [person]
  def people(%{performers: performers}), do: performers

  def default_id([%{id: id}]), do: to_string(id)
  def default_id(_), do: nil

  def service_id(%{visit: %{service_id: id}}, _), do: {:ok, id}
  def service_id(_, form), do: positive_id(form["service"])

  def selected_slots(assigns) do
    Enum.filter(
      assigns.slots,
      &(clock(&1.starts_at, assigns.context.branch) == assigns.form["time"])
    )
  end

  def offset_options(assigns) do
    with {:ok, day} <- date(assigns.form["day"]),
         {:ok, time} <- time(assigns.form["time"]),
         [_, _] = offsets <- Calendar.local_times(day, time, assigns.context.branch) do
      offsets
    else
      _ -> []
    end
  end

  def local_input(datetime, branch), do: format_local(datetime, branch, "%Y-%m-%dT%H:%M")
  def clock(datetime, branch), do: format_local(datetime, branch, "%H:%M")

  def format_local(datetime, branch, format),
    do: RitmicaWeb.Values.local(datetime, branch.time_zone, format)

  def parse_local(<<day::binary-size(10), "T", time::binary-size(5), _::binary>>, default) do
    with {:ok, day} <- date(day),
         {:ok, time} <- time(time),
         do: {day, time},
         else: (_ -> {default, ~T[09:00:00]})
  end

  def parse_local(_, default), do: {default, ~T[09:00:00]}

  def date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} when date.year in 1900..9800 -> {:ok, date}
      _ -> {:error, :invalid_date}
    end
  end

  def date(_), do: {:error, :invalid_date}

  def time(<<value::binary-size(5)>>) do
    case Time.from_iso8601(value <> ":00") do
      {:ok, time} -> {:ok, time}
      _ -> {:error, :invalid_time}
    end
  end

  def time(_), do: {:error, :invalid_time}

  def positive_id(value) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> {:error, :invalid_input}
    end
  end

  def positive_id(_), do: {:error, :invalid_input}

  def spaces(ctx) do
    case Ritmica.Spaces.list_spaces(ctx.actor, ctx.organization.id, ctx.branch.id) do
      {:ok, spaces} -> spaces
      _ -> []
    end
  end

  def preview_space(ctx, rows, exclude_bookings \\ []) do
    Ritmica.Spaces.check_availability(ctx.organization.id, rows,
      exclude_bookings: exclude_bookings
    )
  end

  def report_spaces(ctx, rows), do: Ritmica.Spaces.availability_report(ctx.organization.id, rows)

  def select_space(form, spaces, previous) do
    selected = RitmicaWeb.SpaceField.form_value(spaces, form["service"], form["space_id"])

    form
    |> Map.reject(fn {key, value} ->
      String.starts_with?(key, "series_space_") &&
        (form["service"] != previous["service"] || value == previous["space_id"] ||
           value == selected)
    end)
    |> Map.put("space_id", selected)
  end

  def space_row(ctx, visit, start, id) do
    %{
      branch_id: ctx.branch.id,
      service_id: visit.service_id,
      starts_at: start,
      ends_at: DateTime.add(start, visit.duration_minutes, :minute),
      space_id: id,
      buffer_before_minutes: visit.buffer_before_minutes,
      buffer_after_minutes: visit.buffer_after_minutes
    }
  end

  def error_message({:space, message}, _), do: message

  def error_message({:unavailable, rows}, branch) do
    times = Enum.map_join(rows, ", ", &format_local(&1.starts_at, branch, "%d.%m %H:%M"))
    gettext("Время уже занято или недоступно: %{times}. Выберите другое время.", times: times)
  end

  def error_message({:stale, _}, _),
    do: gettext("Визит изменился. Откройте действие заново и сверьте данные.")

  def error_message({:ambiguous_or_missing_local_time, days}, _),
    do: gettext("Проверьте местное время в эти даты: %{value1}.", value1: Enum.join(days, ", "))

  def error_message(%Ecto.Changeset{}, _),
    do: gettext("Проверьте заполненные поля, включая формат телефона.")

  def error_message(:missing_visitor, _), do: gettext("Введите имя посетителя.")

  def error_message(:same_slot, _), do: gettext("Выберите другое время или исполнителя.")

  def error_message(:break_unavailable, _),
    do: gettext("Выберите свободный интервал в пределах одной смены и даты.")

  def error_message(:invalid_performer, _), do: gettext("Сначала выберите исполнителя.")
  def error_message(:invalid_reason, _), do: gettext("Укажите основание длиной до 255 символов.")

  def error_message(:invalid_series, _),
    do: gettext("Проверьте даты, интервал и окончание повторения.")

  def error_message({:invalid_field, :category}, _),
    do: gettext("Проверьте название категории записи.")

  def error_message(:invalid_recurrence, _),
    do: gettext("Укажите дату, время, интервал от 1 до 52 недель и от 1 до 104 повторений.")

  def error_message(:preview_required, _),
    do: gettext("Проверьте даты и выберите время без конфликтов.")

  def error_message(:stale_preview, _),
    do: gettext("Условия изменились. Выполните предварительный расчёт снова.")

  def error_message(:unavailable, _), do: gettext("Место уже занято или недоступно.")

  def error_message(:ambiguous_time, _),
    do: gettext("Выберите смещение часового пояса для этого времени.")

  def error_message(:missing_time, _), do: gettext("Такого местного времени в эту дату нет.")

  def error_message(:payment_adjustment_required, _),
    do: gettext("Для переноса оплаченного визита выберите равнозначную запись до его начала.")

  def error_message(:payment_pending, _),
    do: gettext("Перенос доступен после сверки платежа.")

  def error_message(:reconciliation_required, _),
    do: gettext("Для исправления дождитесь сверки платежа.")

  def error_message(:too_early, _), do: gettext("Действие пока недоступно по времени визита.")

  def error_message(:idempotency_conflict, _),
    do: gettext("Команда уже принята с другими данными. Откройте действие заново.")

  def error_message(reason, _)
      when reason in [:forbidden, :not_found, :command_unavailable, :invalid_transition],
      do:
        gettext(
          "Действие недоступно для этого визита. Проверьте права, время и состояние записи."
        )

  def error_message(_, _), do: gettext("Проверьте данные и доступность выбранного времени.")
end
