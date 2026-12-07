defmodule RitmicaWeb.OperatorLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  alias Ritmica.{Identity, Organizations, Repo, Workplace}
  alias RitmicaWeb.AdminFields
  import AdminFields, only: [field: 1]
  alias Ritmica.Organizations.{Onboarding, Organization}

  defp localized_contact_fields(),
    do: [
      {"contact_name", gettext("Ответственное лицо"), "text"},
      {"phone", gettext("Рабочий телефон"), "tel"},
      {"email", gettext("Почта"), "email"},
      {"position", gettext("Должность"), "text"},
      {"secondary_contact", gettext("Дополнительный контакт"), "text"},
      {"preferred_channel", gettext("Предпочтительный канал"), "select"},
      {"internal_note", gettext("Внутренняя заметка"), "textarea"}
    ]

  defp localized_cabinet_fields(),
    do: [
      {"owner_name", gettext("Имя владельца"), "text"},
      {"owner_email", gettext("Получатель приглашения"), "email"},
      {"branch_name", gettext("Название филиала"), "text"},
      {"time_zone", gettext("Часовой пояс"), "text"},
      {"branch_address", gettext("Адрес"), "text"}
    ]

  defp localized_blocks(),
    do: [
      online_booking: gettext("Онлайн-запись и сайт"),
      group_classes: gettext("Групповые занятия"),
      payments: gettext("Платежи и касса"),
      passes_and_gift_cards: gettext("Абонементы и сертификаты"),
      crm: gettext("CRM и лояльность"),
      advertising: gettext("Реклама и атрибуция"),
      reports_and_payroll: gettext("Управленческие отчёты и зарплаты")
    ]

  @impl true
  def mount(_, _, socket) do
    {:ok,
     assign(socket,
       data: nil,
       params: %{},
       notice: nil,
       values: %{},
       errors: %{},
       plan: nil,
       selected_blocks: nil,
       blocks:
         Enum.map(
           Organization.block_keys(),
           &{to_string(&1), Keyword.fetch!(localized_blocks(), &1)}
         ),
       finish_key: Workplace.random_token()
     )}
  end

  @impl true
  def handle_params(params, _, socket) do
    {:noreply,
     socket
     |> assign(
       params: params,
       notice: nil,
       errors: %{},
       plan: nil,
       selected_blocks: nil
     )
     |> refresh()}
  end

  @impl true
  def handle_info(:workplace_access_changed, socket), do: {:noreply, refresh(socket)}

  @impl true
  def handle_event(event, params, socket) do
    if authorized?(socket), do: command(event, params, socket), else: {:noreply, refresh(socket)}
  end

  defp command("start", _, %{assigns: %{live_action: :organizations, actor: actor}} = socket) do
    case Onboarding.start(actor) do
      {:ok, draft} -> {:noreply, push_navigate(socket, to: "/operator/drafts/#{draft.id}")}
      error -> outcome(socket, error)
    end
  end

  defp command("search", %{"q" => term}, %{assigns: %{live_action: :organizations}} = socket)
       when is_binary(term) do
    query =
      URI.encode_query(%{q: String.slice(term, 0, 160), tab: list_tab(socket.assigns.params)})

    {:noreply, push_patch(socket, to: "/operator?#{query}", replace: true)}
  end

  defp command("validate-draft", params, %{assigns: %{data: %{draft: draft}}} = socket) do
    values = draft_values(draft, params)
    result = Onboarding.validate_wizard(Map.merge(draft.data, values), min(draft.step, 3), :next)

    {:noreply,
     assign(socket, values: Map.merge(draft.data, values), errors: AdminFields.errors(result))}
  end

  defp command(
         "save",
         %{"revision" => raw} = params,
         %{assigns: %{live_action: :draft, actor: actor, data: %{draft: draft}}} = socket
       ) do
    step = min(draft.step, 3)
    values = draft_values(draft, params)
    socket = assign(socket, values: Map.merge(draft.data, values))

    if revision = AdminFields.id(raw) do
      result =
        case params["direction"] do
          "finish" when step == 3 -> Onboarding.finish_wizard(actor, draft.id, revision, values)
          "next" -> Onboarding.save_wizard(actor, draft.id, revision, step, :next, values)
          "back" -> Onboarding.save_wizard(actor, draft.id, revision, step, :back, values)
          _ -> Onboarding.save_wizard(actor, draft.id, revision, step, :stay, values)
        end

      editor_outcome(socket, result, "onboarding-step-#{step}")
    else
      outcome(socket, {:error, :invalid_draft})
    end
  end

  defp command(
         "contacts",
         params,
         %{assigns: %{actor: actor, data: %{organization: org, tab: "contacts"}}} = socket
       ) do
    values = Map.take(params, ["name" | field_names(localized_contact_fields())])
    card_revision = if params["card_revision"] == "new", do: :new, else: params["card_revision"]

    case Organizations.update_operator_profile(
           actor,
           org.id,
           values,
           params["revision"],
           card_revision
         ) do
      {:ok, _} ->
        {:noreply,
         socket
         |> push_event("admin:saved", %{id: "operator-contacts"})
         |> push_patch(to: organization_tab(org.id, "overview", socket.assigns.params))}

      error ->
        editor_outcome(assign(socket, values: values), error, "operator-contacts")
    end
  end

  defp command(
         "validate-contacts",
         params,
         %{assigns: %{data: %{organization: org} = data}} = socket
       ) do
    values = Map.take(params, ["name" | field_names(localized_contact_fields())])

    changesets = [
      Organizations.name_changeset(org, values),
      Organizations.operator_contact_changeset(org, data.card, values)
    ]

    errors =
      changesets
      |> Enum.reject(&is_nil/1)
      |> Enum.map(&AdminFields.errors({:error, &1}))
      |> Enum.reduce(%{}, &Map.merge/2)

    {:noreply, assign(socket, values: values, errors: errors)}
  end

  defp command(
         "invite-owner",
         params,
         %{assigns: %{actor: actor, data: %{organization: org, invitation: nil}}} = socket
       ) do
    outcome(socket, Identity.invite_first_owner(actor, org.id, params["email"], params["name"]))
  end

  defp command(
         "resend",
         %{"id" => id},
         %{assigns: %{actor: actor, data: %{organization: org}}} = socket
       ) do
    outcome(socket, Identity.resend_owner_invitation(actor, org.id, AdminFields.id(id)))
  end

  defp command(
         "preview-blocks",
         params,
         %{assigns: %{actor: actor, data: %{organization: org}}} = socket
       ) do
    blocks =
      case params["blocks"] do
        checked when is_list(checked) -> checked
        _ -> []
      end

    socket = assign(socket, :selected_blocks, blocks)

    case Organizations.preview_blocks(actor, org.id, blocks) do
      {:ok, plan} ->
        {:noreply, assign(socket, plan: Map.put(plan, :selected, blocks), notice: nil)}

      error ->
        outcome(socket, error)
    end
  end

  defp command("change-blocks", _, socket), do: {:noreply, assign(socket, plan: nil, notice: nil)}

  defp command(
         "confirm-blocks",
         _,
         %{assigns: %{actor: actor, data: %{organization: org}, plan: plan}} = socket
       )
       when not is_nil(plan) do
    case Organizations.set_blocks(actor, org.id, plan.selected, plan.revision) do
      {:error, :stale_preview} ->
        {:noreply,
         socket
         |> assign(plan: nil)
         |> refresh()
         |> assign(notice: gettext("Обязательства изменились. Рассчитайте изменения заново."))}

      result ->
        outcome(socket, result)
    end
  end

  defp command("retry", _, socket), do: {:noreply, refresh(socket)}

  defp command(_, _, socket), do: {:noreply, refresh(socket)}

  defp draft_values(draft, params) do
    case min(draft.step, 3) do
      1 -> Map.take(params, ["name" | field_names(localized_contact_fields())])
      2 -> Map.take(params, field_names(localized_cabinet_fields()))
      3 -> %{"blocks" => Map.get(params, "blocks", [])}
    end
  end

  defp field_names(fields), do: Enum.map(fields, &elem(&1, 0))

  defp refresh(socket) do
    if authorized?(socket) do
      case load(socket.assigns.actor, socket.assigns.live_action, socket.assigns.params) do
        {:ok, data} -> assign(socket, data: data, values: data[:values] || %{})
        _ -> assign(socket, data: nil, notice: gettext("Объект недоступен."))
      end
    else
      socket |> assign(data: nil) |> redirect(to: "/operator/sign-in")
    end
  end

  defp authorized?(socket) do
    %{actor: actor, work_token: token} = socket.assigns
    match?({:ok, %{account_id: ^actor}}, Workplace.authenticate(token, "operator"))
  end

  defp load(actor, :organizations, params) do
    with {:ok, orgs} <- Organizations.operator_registry(actor),
         {:ok, drafts} <- Onboarding.active(actor),
         do: {:ok, %{orgs: filter(orgs, params), drafts: filter(drafts, params)}}
  end

  defp load(actor, :draft, %{"id" => id}) do
    with {:ok, id} <- id_param(id),
         {:ok, draft} <- Onboarding.get(actor, id),
         do: {:ok, %{draft: draft, values: draft.data}}
  end

  defp load(actor, :organization, %{"id" => raw} = params) do
    with id when is_integer(id) <- AdminFields.id(raw),
         {:ok, org} <- Organizations.get_for_operator(actor, id),
         {:ok, [summary]} <- Organizations.operator_registry(actor, id),
         {:ok, branches} <- Organizations.branches_for_operator(actor, id),
         {:ok, invite} <- Identity.owner_invitation(actor, id) do
      card =
        case Organizations.get_onboarding_card(actor, id) do
          {:ok, card} -> card
          {:error, :not_found} -> nil
        end

      values =
        Map.new(localized_contact_fields(), fn {key, _, _} ->
          {key, card && Map.fetch!(card, String.to_existing_atom(key))}
        end)

      {:ok,
       %{
         organization: org,
         summary: summary,
         branches: branches,
         invitation: invite,
         values: Map.put(values, "name", org.name),
         card: card,
         card_revision: if(card, do: Repo.revision(card), else: "new"),
         tab: organization_tab(params)
       }}
    else
      _ -> {:error, :not_found}
    end
  end

  defp organization_tab(%{"tab" => tab}) when tab in ~w(contacts access blocks), do: tab
  defp organization_tab(_), do: "overview"

  defp list_tab(%{"tab" => "drafts"}), do: "drafts"
  defp list_tab(_), do: "organizations"

  defp filter(rows, params) do
    query = params |> search_term() |> String.trim() |> String.downcase()

    Enum.filter(
      rows,
      &String.contains?(String.downcase(&1.name || gettext("Новая организация")), query)
    )
  end

  defp editor_outcome(socket, result, id) do
    event = if match?({:ok, _}, result), do: "admin:saved", else: "admin:invalid"
    outcome(push_event(socket, event, %{id: id}), result)
  end

  defp outcome(socket, {:ok, _}),
    do:
      {:noreply,
       socket
       |> refresh()
       |> assign(notice: gettext("Сохранено."), errors: %{}, plan: nil, selected_blocks: nil)}

  defp outcome(socket, {:error, reason} = error),
    do: {:noreply, assign(socket, notice: error_text(reason), errors: AdminFields.errors(error))}

  defp error_text(:stale_editor), do: gettext("Данные изменились. Откройте актуальную версию.")

  defp error_text({:stale, _}), do: gettext("Данные изменились. Откройте актуальную версию.")

  defp error_text(:already_invited),
    do: gettext("Доступ владельца уже настроен. Обновите состояние.")

  defp error_text(_), do: gettext("Проверьте данные операции.")

  defp id_param(value) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> {:error, :invalid_input}
    end
  end

  defp id_param(_), do: {:error, :invalid_input}

  defp invite_status(%{accepted: true}), do: gettext("Принято")
  defp invite_status(%{expired: true}), do: gettext("Истекло")
  defp invite_status(nil), do: gettext("Приглашение не выдано")
  defp invite_status(_), do: gettext("Ожидает принятия")

  defp registry_status(%{accepted_at: %DateTime{}}), do: gettext("Принято")
  defp registry_status(%{invitation_id: nil}), do: gettext("Приглашение не выдано")

  defp registry_status(%{expires_at: expires}) do
    if DateTime.compare(expires, DateTime.utc_now()) == :gt,
      do: gettext("Ожидает принятия"),
      else: gettext("Истекло")
  end

  defp delivery_status("pending"), do: gettext("В очереди")
  defp delivery_status("sending"), do: gettext("В обработке")
  defp delivery_status("accepted"), do: gettext("Принято почтовым провайдером")
  defp delivery_status("unknown"), do: gettext("Результат отправки уточняется")
  defp delivery_status("delivered"), do: gettext("Доставлено")
  defp delivery_status("failed"), do: gettext("Ошибка отправки")
  defp delivery_status("skipped"), do: gettext("Отменено")
  defp delivery_status(_), do: gettext("Статус доставки недоступен")

  defp cabinet_error_key("branch_name"), do: "name"
  defp cabinet_error_key("branch_address"), do: "address"
  defp cabinet_error_key(name), do: name

  defp cabinet_fields, do: localized_cabinet_fields()
  defp block_title(block), do: Keyword.fetch!(localized_blocks(), block)

  defp masked(address) do
    if String.contains?(address, "@"),
      do: Ritmica.Mail.mask(address),
      else: gettext("Проверьте адрес почты")
  end

  defp registry_link(base, params) do
    query =
      if params["return_tab"] == "drafts", do: %{"tab" => "drafts"}, else: %{}

    query =
      case search_term(%{"q" => params["return_q"]}) do
        "" -> query
        term -> Map.put(query, "q", term)
      end

    with_query(base, query)
  end

  defp registry_context(params) do
    case search_term(params) do
      "" -> %{}
      term -> %{"return_tab" => list_tab(params), "return_q" => term}
    end
  end

  defp organization_tab(id, tab, params) do
    query = params |> Map.take(~w(return_tab return_q)) |> Map.put("tab", tab)
    with_query("/operator/organizations/#{id}", query)
  end

  defp with_query(base, query) when map_size(query) == 0, do: base
  defp with_query(base, query), do: base <> "?" <> URI.encode_query(query)

  defp search_term(%{"q" => term}) when is_binary(term), do: String.slice(term, 0, 160)
  defp search_term(_), do: ""

  defp step_name(step),
    do:
      Enum.at(
        [
          gettext("Контакты"),
          gettext("Кабинет"),
          gettext("Блоки"),
          gettext("Адрес и публикация")
        ],
        step - 1
      )

  defp contact_fields(assigns) do
    {primary, additional} = Enum.split(localized_contact_fields(), 3)
    assigns = assign(assigns, primary: primary, additional: additional)

    ~H"""
    <.contact_field :for={field <- @primary} field={field} values={@values} errors={@errors} />
    <RitmicaWeb.Disclosure.section class="operator-extra" open={Enum.any?(@additional, fn {key, _, _} -> @errors[key] end)}>
      <:title>{gettext("Дополнительные сведения")}</:title>
      <div class="admin-stack">
        <.contact_field :for={field <- @additional} field={field} values={@values} errors={@errors} />
      </div>
    </RitmicaWeb.Disclosure.section>
    """
  end

  defp contact_field(assigns) do
    {name, label, type} = assigns.field
    assigns = assign(assigns, name: name, label: label, type: type)

    ~H"""
    <.field name={@name} label={@label} type={@type}
      options={[{gettext("Не выбран"), ""}, {gettext("Почта"), "email"}, {gettext("Телефон"), "phone"}]}
      value={@values[@name]} error={@errors[@name]} />
    """
  end

  defp block_fields(assigns) do
    ~H"""
    <fieldset class="admin-options">
      <legend>{gettext("Состав кабинета")}</legend>
      <SaladUI.Label.label :for={{block, title} <- @blocks}>
        <RitmicaWeb.WorkplaceControls.checkbox name="blocks[]" value={block} checked={block in @selected} />
        {title}
      </SaladUI.Label.label>
    </fieldset>
    """
  end
end
