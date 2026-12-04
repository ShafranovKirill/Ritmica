defmodule RitmicaWeb.OperatorLive do
  @moduledoc false
  use Phoenix.LiveView, log: false

  alias Ritmica.{Identity, Organizations, Publication, SiteAddresses, Workplace}
  alias RitmicaWeb.AdminFields
  import AdminFields, only: [field: 1]
  alias Ritmica.Organizations.{Onboarding, Organization}

  @contact_fields [
    {"contact_name", "Ответственное лицо", "text"},
    {"phone", "Рабочий телефон", "tel"},
    {"email", "Рабочий email", "email"},
    {"position", "Должность", "text"},
    {"secondary_contact", "Дополнительный контакт", "text"},
    {"preferred_channel", "Предпочтительный канал", "select"},
    {"internal_note", "Внутренняя заметка", "textarea"}
  ]
  @cabinet_fields [
    {"owner_name", "Имя владельца", "text"},
    {"owner_email", "Получатель приглашения", "email"},
    {"branch_name", "Название филиала", "text"},
    {"time_zone", "Часовой пояс", "text"},
    {"branch_address", "Адрес", "text"}
  ]
  @blocks [
    online_booking: "Онлайн-запись и сайт",
    group_classes: "Групповые занятия",
    payments: "Платежи и касса",
    passes_and_gift_cards: "Абонементы и сертификаты",
    crm: "CRM и лояльность",
    advertising: "Реклама и атрибуция",
    reports_and_payroll: "Управленческие отчёты и зарплаты"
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
       site_review: nil,
       version_preview: nil,
       blocks: Enum.map(Organization.block_keys(), &{to_string(&1), Keyword.fetch!(@blocks, &1)}),
       zones: AdminFields.zones(),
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
       selected_blocks: nil,
       site_review: nil,
       version_preview: nil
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
         %{assigns: %{actor: actor, data: %{organization: org}}} = socket
       ) do
    values = Map.take(params, field_names(@contact_fields))

    editor_outcome(
      assign(socket, values: values),
      Organizations.put_onboarding_card(actor, org.id, values),
      "operator-contacts"
    )
  end

  defp command("validate-contacts", params, %{assigns: %{data: %{organization: _}}} = socket) do
    values = Map.take(params, field_names(@contact_fields))

    changeset =
      Ritmica.Organizations.OnboardingCard.changeset(
        %Ritmica.Organizations.OnboardingCard{},
        values
      )

    {:noreply, assign(socket, values: values, errors: AdminFields.errors({:error, changeset}))}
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
         |> assign(notice: "Обязательства изменились. Рассчитайте изменения заново.")}

      result ->
        outcome(socket, result)
    end
  end

  defp command("retry", _, socket), do: {:noreply, refresh(socket)}

  defp command(
         "claim",
         %{"kind" => kind, "host" => host},
         %{assigns: %{live_action: :site, actor: actor, data: %{org: org}}} = socket
       )
       when kind in ["subdomain", "custom"] do
    kind = if kind == "subdomain", do: :subdomain, else: :custom
    outcome(socket, SiteAddresses.claim(actor, org, kind, host))
  end

  defp command(
         event,
         %{"id" => id},
         %{assigns: %{live_action: :site, actor: actor, data: %{org: org}}} = socket
       )
       when event in ["verify", "primary"] do
    with {:ok, id} <- id_param(id) do
      result =
        if event == "verify",
          do: SiteAddresses.verify(actor, org, id),
          else: SiteAddresses.set_primary(actor, org, id)

      outcome(socket, result)
    else
      error -> outcome(socket, error)
    end
  end

  defp command(
         "ready",
         %{"revision" => revision, "reason" => reason},
         %{assigns: %{live_action: :site, actor: actor, data: %{org: org}}} = socket
       ) do
    with {:ok, revision} <- id_param(revision) do
      outcome(socket, Publication.mark_ready(actor, org, revision, reason))
    else
      error -> outcome(socket, error)
    end
  end

  defp command("review", _, %{assigns: %{live_action: :site}} = socket) do
    socket = refresh(socket)

    review =
      case socket.assigns.data do
        %{page: %{revision: revision} = page} ->
          %{page: page, revision: revision, key: Workplace.random_token()}

        _ ->
          nil
      end

    {:noreply, assign(socket, site_review: review, version_preview: nil, notice: nil)}
  end

  defp command(
         "publish",
         %{"revision" => revision},
         %{assigns: %{live_action: :site, actor: actor, data: %{org: org}, site_review: review}} =
           socket
       )
       when not is_nil(review) do
    with {:ok, expected} <- id_param(revision),
         true <- expected == review.revision,
         {:ok, _} <- Publication.publish(actor, org, expected, review.key) do
      {:noreply, socket |> refresh() |> assign(notice: "Версия опубликована.")}
    else
      false -> outcome(socket, {:error, :publication_not_ready})
      error -> outcome(socket, error)
    end
  end

  defp command(
         "version-preview",
         %{"id" => raw},
         %{assigns: %{live_action: :site, actor: actor, data: %{org: org}}} = socket
       ) do
    with {:ok, version} <- id_param(raw),
         {:ok, content} <- Publication.preview_version(actor, org, version) do
      {:noreply,
       assign(socket,
         site_review: nil,
         version_preview: %{id: version, content: content},
         notice: nil
       )}
    else
      error -> outcome(socket, error)
    end
  end

  defp command(
         "rollback",
         %{"id" => raw},
         %{
           assigns: %{
             live_action: :site,
             actor: actor,
             data: %{org: org},
             version_preview: %{id: reviewed}
           }
         } = socket
       ) do
    with {:ok, ^reviewed} <- id_param(raw),
         {:ok, _} <- Publication.rollback(actor, org, reviewed) do
      {:noreply,
       socket |> refresh() |> assign(version_preview: nil, notice: "Версия восстановлена.")}
    else
      _ -> outcome(socket, {:error, :version_unavailable})
    end
  end

  defp command(
         "unpublish",
         _,
         %{assigns: %{live_action: :site, actor: actor, data: %{org: org}}} = socket
       ) do
    case Publication.unpublish(actor, org) do
      {:ok, _} ->
        {:noreply,
         socket |> refresh() |> assign(site_review: nil, notice: "Сайт снят с публикации.")}

      error ->
        outcome(socket, error)
    end
  end

  defp command(_, _, socket), do: {:noreply, refresh(socket)}

  defp draft_values(draft, params) do
    case min(draft.step, 3) do
      1 -> Map.take(params, ["name" | field_names(@contact_fields)])
      2 -> Map.take(params, field_names(@cabinet_fields))
      3 -> %{"blocks" => Map.get(params, "blocks", [])}
    end
  end

  defp field_names(fields), do: Enum.map(fields, &elem(&1, 0))

  defp refresh(socket) do
    if authorized?(socket) do
      case load(socket.assigns.actor, socket.assigns.live_action, socket.assigns.params) do
        {:ok, data} -> assign(socket, data: data, values: data[:values] || %{})
        _ -> assign(socket, data: nil, notice: "Объект недоступен.")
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
         {:ok, invite} <- Identity.owner_invitation(actor, id) do
      values =
        case Organizations.get_onboarding_card(actor, id) do
          {:ok, card} ->
            Map.new(@contact_fields, fn {key, _, _} ->
              {key, Map.fetch!(card, String.to_existing_atom(key))}
            end)

          {:error, :not_found} ->
            %{}
        end

      {:ok,
       %{
         organization: org,
         summary: summary,
         invitation: invite,
         values: values,
         tab: organization_tab(params)
       }}
    else
      _ -> {:error, :not_found}
    end
  end

  defp load(actor, :site, %{"id" => id}) do
    with {:ok, id} <- id_param(id),
         {:ok, org} <- Organizations.get_for_operator(actor, id),
         true <- RitmicaWeb.PublicationLive.enabled?(org),
         {:ok, addresses} <- SiteAddresses.list(actor, id),
         {:ok, versions} <- Publication.versions(actor, id),
         {:ok, catalog} <- Publication.preview_catalog(actor, id) do
      page =
        case Publication.preview(actor, id) do
          {:ok, page} -> page
          _ -> nil
        end

      ready_url =
        case SiteAddresses.ready_url(id) do
          {:ok, url} -> url
          _ -> nil
        end

      published =
        if org.catalog_public && versions.current,
          do: %{version: versions.current, url: ready_url || Publication.permanent_url(org.slug)}

      {:ok,
       %{
         org: id,
         name: org.name,
         addresses: addresses,
         page: page,
         versions: versions.versions,
         catalog: catalog,
         ready_url: ready_url,
         published: published
       }}
    else
      _ -> {:error, :not_found}
    end
  end

  defp address_status(:verified), do: "Подтверждено"
  defp address_status(:failed), do: "Проверка не пройдена"
  defp address_status(_), do: "Ожидает проверки"

  defp ready_address?(address),
    do: Enum.all?([address.ownership, address.dns, address.https], &(&1 == :verified))

  defp organization_tab(%{"tab" => tab}) when tab in ~w(contacts access blocks), do: tab
  defp organization_tab(_), do: "overview"

  defp list_tab(%{"tab" => "drafts"}), do: "drafts"
  defp list_tab(_), do: "organizations"

  defp filter(rows, params) do
    query = params |> search_term() |> String.trim() |> String.downcase()
    Enum.filter(rows, &String.contains?(String.downcase(&1.name || "Новая организация"), query))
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
       |> assign(notice: "Сохранено.", errors: %{}, plan: nil, selected_blocks: nil)}

  defp outcome(socket, {:error, reason} = error),
    do: {:noreply, assign(socket, notice: error_text(reason), errors: AdminFields.errors(error))}

  defp error_text({:stale, _}), do: "Данные изменились. Откройте актуальную версию."
  defp error_text(:already_invited), do: "Доступ владельца уже настроен. Обновите состояние."
  defp error_text(:address_not_ready), do: "Адрес ещё не готов."
  defp error_text(:address_unavailable), do: "Адрес недоступен."
  defp error_text(:verification_unavailable), do: "Проверка адреса временно недоступна."
  defp error_text(:version_unavailable), do: "Откройте нужную версию и повторите действие."
  defp error_text(:publication_not_ready), do: "Эта ревизия ещё не согласована."
  defp error_text(_), do: "Проверьте данные операции."

  defp id_param(value) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> {:error, :invalid_input}
    end
  end

  defp id_param(_), do: {:error, :invalid_input}

  defp invite_status(%{accepted: true}), do: "Принято"
  defp invite_status(%{expired: true}), do: "Истекло"
  defp invite_status(nil), do: "Приглашение не выдано"
  defp invite_status(_), do: "Ожидает принятия"

  defp registry_status(%{accepted_at: %DateTime{}}), do: "Принято"
  defp registry_status(%{invitation_id: nil}), do: "Приглашение не выдано"

  defp registry_status(%{expires_at: expires}) do
    if DateTime.compare(expires, DateTime.utc_now()) == :gt,
      do: "Ожидает принятия",
      else: "Истекло"
  end

  defp delivery_status("pending"), do: "В очереди"
  defp delivery_status("sending"), do: "В обработке"
  defp delivery_status("accepted"), do: "Принято почтовым провайдером"
  defp delivery_status("unknown"), do: "Результат отправки уточняется"
  defp delivery_status("delivered"), do: "Доставлено"
  defp delivery_status("failed"), do: "Ошибка отправки"
  defp delivery_status("skipped"), do: "Отменено"
  defp delivery_status(_), do: "Статус доставки недоступен"

  defp cabinet_error_key("branch_name"), do: "name"
  defp cabinet_error_key("branch_address"), do: "address"
  defp cabinet_error_key(name), do: name

  defp cabinet_fields, do: @cabinet_fields
  defp block_title(block), do: Keyword.fetch!(@blocks, block)

  defp masked(address) do
    if String.contains?(address, "@"), do: Ritmica.Mail.mask(address), else: "Проверьте email"
  end

  defp search_term(%{"q" => term}) when is_binary(term), do: String.slice(term, 0, 160)
  defp search_term(_), do: ""

  defp step_name(step),
    do: Enum.at(["Контакты", "Кабинет", "Блоки", "Адрес и публикация"], step - 1)

  defp contact_fields(assigns) do
    assigns = assign(assigns, :fields, @contact_fields)

    ~H"""
    <.field :for={{name, label, type} <- @fields} name={name} label={label} type={type}
      options={[{"Не выбран", ""}, {"Email", "email"}, {"Телефон", "phone"}]}
      value={@values[name]} error={@errors[name]} />
    """
  end

  defp block_fields(assigns) do
    ~H"""
    <fieldset class="admin-options">
      <legend>Состав кабинета</legend>
      <p class="admin-tag">Базовый кабинет подключён всегда</p>
      <label :for={{block, title} <- @blocks}>
        <input type="checkbox" name="blocks[]" value={block} checked={block in @selected} />
        {title}
      </label>
    </fieldset>
    """
  end
end
