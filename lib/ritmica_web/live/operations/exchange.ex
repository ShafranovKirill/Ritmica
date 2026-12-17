defmodule RitmicaWeb.OperationsLive.Exchange do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  alias Ritmica.{DataExchange, Workplace}

  @impl true
  def mount(socket) do
    {:ok,
     socket
     |> assign(notice: nil, export: nil, pending_operation: nil)
     |> allow_upload(:workbook, accept: ~w(.xlsx), max_entries: 1, max_file_size: 2_000_000)}
  end

  @impl true
  def update(%{operation: operation} = assigns, socket) do
    socket =
      if socket.assigns[:operation] != operation do
        notice =
          if socket.assigns.pending_operation == operation,
            do: gettext("Операция импорта открыта.")

        assign(socket, notice: notice, pending_operation: nil)
      else
        socket
      end

    {:ok, socket |> assign(assigns) |> load_result()}
  end

  @impl true
  def handle_event(event, _, socket) do
    %{actor: actor, work_token: token} = socket.assigns

    case Workplace.authenticate(token, "staff") do
      {:ok, %{account_id: ^actor}} -> {:noreply, command(event, socket)}
      _ -> {:noreply, redirect(socket, to: "/admin/sign-in")}
    end
  end

  defp command("retry", socket), do: socket |> assign(notice: nil) |> load_result()

  defp command("import", socket) do
    %{actor: actor, org_id: org, branch: branch, kind: kind} = socket.assigns

    with {[_], []} <- uploaded_entries(socket, :workbook),
         [{:ok, bytes}] <-
           consume_uploaded_entries(socket, :workbook, fn %{path: path}, _ ->
             {:ok, File.read(path)}
           end),
         {:ok, operation} <- DataExchange.import_file(actor, org, branch.id, kind, bytes) do
      socket =
        if socket.assigns.operation == operation do
          assign(socket, notice: gettext("Операция импорта открыта."))
        else
          assign(socket, pending_operation: operation)
        end

      push_patch(socket, to: socket.assigns.operation_path.(operation))
    else
      {:error, reason} -> assign(socket, notice: message(reason))
      _ -> assign(socket, notice: message(:invalid_workbook))
    end
  end

  defp command("export", socket) do
    %{actor: actor, org_id: org, branch: branch, kind: kind} = socket.assigns

    case DataExchange.prepare_export(actor, org, branch.id, kind) do
      {:ok, file} -> assign(socket, export: file, notice: gettext("Файл готов."))
      {:error, reason} -> assign(socket, notice: message(reason))
    end
  end

  defp command(_, socket), do: socket

  defp load_result(%{assigns: %{operation: nil}} = socket), do: assign(socket, result: nil)

  defp load_result(socket) do
    %{actor: actor, org_id: org, operation: operation, branch: branch, kind: kind} =
      socket.assigns

    assign(socket, result: DataExchange.import_result(actor, org, operation, branch.id, kind))
  rescue
    DBConnection.ConnectionError -> assign(socket, result: {:error, :offline})
  end

  attr(:operation, :integer, required: true)
  attr(:result, :any, required: true)
  attr(:target, Phoenix.LiveComponent.CID, required: true)

  defp import_result(assigns) do
    ~H"""
    <div id="import-result" class="admin-stack">
      <h3>{gettext("Импорт №")}{@operation}</h3>
      <p :if={match?({:error, _}, @result)}>{message(elem(@result, 1))}</p>
      <p :if={match?({:ok, %{"status" => "pending"}}, @result)}>{gettext("Импорт обрабатывается.")}</p>
      <p :if={match?({:ok, %{"status" => "invalid_workbook"}}, @result)}>
        {gettext("Проверьте формат, имена колонок и допустимое количество строк.")}
      </p>
      <div :if={rows = result_rows(@result)} class="ops-table">
        <p>{gettext("Успешно:")} {Enum.count(rows, fn {_, result} -> Map.has_key?(result, "id") end)}, {gettext("с ошибками:")} {Enum.count(rows, fn {_, result} -> Map.has_key?(result, "error") end)}</p>
        <.live_component :let={page_rows} module={RitmicaWeb.TableCollection} id="import-row-list" rows={rows}
          orders={[{"row", gettext("По номеру строки"), fn {number, _} -> String.to_integer(number) end}, {"errors", gettext("Сначала ошибки"), fn {number, result} -> {is_nil(result["error"]), String.to_integer(number)} end}]}>
          <RitmicaWeb.DataTable.table :if={rows != []}>
            <SaladUI.Table.table_header><SaladUI.Table.table_row><SaladUI.Table.table_head>{gettext("Строка")}</SaladUI.Table.table_head><SaladUI.Table.table_head>{gettext("Результат")}</SaladUI.Table.table_head><SaladUI.Table.table_head>{gettext("Причина")}</SaladUI.Table.table_head></SaladUI.Table.table_row></SaladUI.Table.table_header>
            <SaladUI.Table.table_body>
              <SaladUI.Table.table_row :for={{number, result} <- page_rows}>
                <SaladUI.Table.table_cell data-label={gettext("Строка")}>{number}</SaladUI.Table.table_cell>
                <SaladUI.Table.table_cell data-label={gettext("Результат")}>{if result["id"], do: gettext("Создано №%{id}", id: result["id"]), else: gettext("Ошибка")}</SaladUI.Table.table_cell>
                <SaladUI.Table.table_cell data-label={gettext("Причина")}>{import_error(result["error"])}</SaladUI.Table.table_cell>
              </SaladUI.Table.table_row>
            </SaladUI.Table.table_body>
          </RitmicaWeb.DataTable.table>
        </.live_component>
      </div>
      <SaladUI.Button.button variant="outline" phx-click="retry" phx-target={@target} class="work-button work-outline">{gettext("Обновить состояние")}</SaladUI.Button.button>
    </div>
    """
  end

  defp result_rows({:ok, %{"rows" => rows}}),
    do: Enum.sort_by(rows, fn {num, _} -> String.to_integer(num) end)

  defp result_rows(_), do: nil

  defp import_error(nil), do: "—"
  defp import_error("validation"), do: gettext("Ошибка проверки полей")
  defp import_error("invalid_phone"), do: gettext("Введите корректный телефон")
  defp import_error("invalid_row"), do: gettext("Проверьте обязательные поля и формат данных")
  defp import_error("not_found"), do: gettext("Объект недоступен в выбранном филиале")
  defp import_error("unavailable"), do: gettext("Время недоступно")
  defp import_error(value), do: value

  defp upload_message(:too_large), do: gettext("Размер файла превышает 2 МБ.")
  defp upload_message(:not_accepted), do: gettext("Выберите файл .xlsx.")
  defp upload_message(:too_many_files), do: gettext("Загрузите один файл.")

  defp import_columns(:customers), do: gettext("Колонки: name, phone")

  defp import_columns(:bookings),
    do: gettext("Колонки: customer_id, service_id, performer_id, starts_at, session_id")

  defp export_description(:customers), do: gettext("Клиентская база с контактами")
  defp export_description(:bookings), do: gettext("Визиты со статусами и идентификаторами")

  defp message(:forbidden), do: gettext("Операция недоступна для вашей роли.")
  defp message(:not_found), do: gettext("Объект недоступен.")
  defp message(:offline), do: gettext("Не удалось загрузить данные. Повторите попытку.")

  defp message(:export_too_large),
    do: gettext("В филиале больше 1000 строк. Файл не подготовлен.")

  defp message(:invalid_workbook), do: gettext("Выберите корректный файл .xlsx.")
  defp message(:already_imported), do: gettext("Этот файл уже принят от другого пользователя.")
  defp message(_), do: gettext("Операцию не удалось выполнить. Повторите попытку.")
end
