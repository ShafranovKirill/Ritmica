defmodule RitmicaWeb.StaffPersonnelEditor do
  use Phoenix.LiveComponent
  use Gettext, backend: Ritmica.Gettext
  alias Ritmica.StaffPersonnel
  alias RitmicaWeb.{AdminFields, WorkplaceScope}

  @impl true
  def update(assigns, socket) do
    {:ok,
     socket
     |> assign(assigns)
     |> assign_new(:editing, fn -> false end)
     |> assign_new(:values, fn -> Map.from_struct(assigns.record) end)
     |> assign_new(:notice, fn -> nil end)
     |> assign_new(:errors, fn -> %{} end)}
  end

  @impl true
  def handle_event("edit", _, socket) do
    a = socket.assigns

    with true <- WorkplaceScope.authenticated?(socket) && !a.archived,
         {:ok, record} <- StaffPersonnel.read(a.actor, a.org, a.scope, a.target) do
      {:noreply,
       assign(socket,
         editing: true,
         record: record,
         values: Map.from_struct(record),
         errors: %{},
         notice: nil,
         revision: if(record.id, do: Ritmica.Revision.of(record), else: :new)
       )}
    else
      _ -> denied(socket)
    end
  end

  def handle_event("cancel", _, socket),
    do:
      {:noreply,
       assign(socket,
         editing: false,
         values: Map.from_struct(socket.assigns.record),
         errors: %{},
         notice: nil
       )}

  def handle_event("save", %{"personnel" => attrs}, socket) do
    a = socket.assigns

    if a.editing && WorkplaceScope.authenticated?(socket) do
      case StaffPersonnel.save(a.actor, a.org, a.scope, a.target, attrs, a.revision) do
        {:ok, record} ->
          {:noreply,
           assign(socket,
             editing: false,
             record: record,
             values: Map.from_struct(record),
             errors: %{},
             notice: gettext("Данные сохранены")
           )}

        {:error, %Ecto.Changeset{} = cs} ->
          {:noreply,
           socket
           |> assign(errors: AdminFields.errors({:error, cs}), values: attrs, notice: nil)
           |> push_event("editor:invalid", %{id: a.id <> "-form"})}

        {:error, :stale_editor} ->
          {:noreply,
           assign(socket,
             notice: gettext("Данные изменились. Откройте редактирование заново."),
             editing: false,
             values: Map.from_struct(a.record)
           )}

        _ ->
          denied(socket)
      end
    else
      denied(socket)
    end
  end

  defp denied(socket), do: {:noreply, push_navigate(socket, to: "/panel")}

  defp groups do
    [
      {gettext("Личные данные"),
       [
         {:first_name, gettext("Имя"), "text", "Елена"},
         {:last_name, gettext("Фамилия"), "text", "Кукушкина"},
         {:middle_name, gettext("Отчество"), "text", "Александровна"},
         {:phone, gettext("Номер телефона"), "tel", "+7 981 123 45-67"},
         {:citizenship, gettext("Гражданство"), "text", nil},
         {:gender, gettext("Пол"), "select", nil}
       ]},
      {gettext("Работа"),
       [
         {:hired_on, gettext("Дата приёма на работу"), "date", nil},
         {:permit_expires_on, gettext("Дата окончания регистрации/патента"), "date", nil}
       ]},
      {gettext("Документы"),
       [
         {:passport, gettext("Паспортные данные"), "textarea", nil},
         {:tax_id, gettext("ИНН"), "text", nil},
         {:insurance_number, gettext("Номер страхового свидетельства (СНИЛС)"), "text", nil}
       ]}
    ]
  end

  defp genders,
    do: [
      {gettext("Неизвестно"), "unknown"},
      {gettext("Мужской"), "male"},
      {gettext("Женский"), "female"}
    ]

  defp value(values, key), do: Map.get(values, key, values[to_string(key)])

  defp display(:gender, v),
    do: Enum.find_value(genders(), "—", fn {label, key} -> if key == to_string(v), do: label end)

  defp display(_, %Date{} = d), do: Calendar.strftime(d, "%d.%m.%Y")
  defp display(_, v), do: v || "—"

  @impl true
  def render(assigns) do
    ~H"""
    <section class="work-card staff-profile-card" id={@id}>
      <header class="staff-section-heading">
        <h2>{gettext("Доп. информация")}</h2>
        <RitmicaWeb.WorkplaceControls.button :if={!@editing && !@archived} type="button" variant="outline" phx-click="edit" phx-target={@myself}>{gettext("Изменить")}</RitmicaWeb.WorkplaceControls.button>
      </header>
      <RitmicaWeb.WorkplaceControls.toast :if={@notice}>{@notice}</RitmicaWeb.WorkplaceControls.toast>
      <form id={@id <> "-form"} data-admin-editor :if={@editing} phx-submit="save" phx-target={@myself} autocomplete="off" class="admin-stack">
        <fieldset :for={{title, fields} <- groups()} class="staff-personnel-group">
          <legend>{title}</legend>
          <div class="staff-editor-fields">
            <AdminFields.field :for={{key, label, type, placeholder} <- fields}
              id={"personnel-#{key}"} name={"personnel[#{key}]"} label={label} type={type}
              value={value(@values,key)} placeholder={placeholder} error={@errors[to_string(key)]}
              options={if key == :gender, do: genders(), else: []}/>
          </div>
        </fieldset>
        <div class="admin-actions">
          <RitmicaWeb.WorkplaceControls.button type="submit" variant="primary">{gettext("Сохранить")}</RitmicaWeb.WorkplaceControls.button>
          <RitmicaWeb.WorkplaceControls.button type="button" variant="outline" data-editor-exit phx-click="cancel" phx-target={@myself}>{gettext("Отмена")}</RitmicaWeb.WorkplaceControls.button>
        </div>
      </form>
      <div :if={!@editing} class="admin-stack">
        <section :for={{title, fields} <- groups()}>
          <h3>{title}</h3>
          <dl class="staff-extra"><div :for={{key,label,_,_} <- fields}><dt>{label}</dt><dd>{display(key,value(@values,key))}</dd></div></dl>
        </section>
      </div>
    </section>
    """
  end
end
