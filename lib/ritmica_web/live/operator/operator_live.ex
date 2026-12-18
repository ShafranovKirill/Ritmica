defmodule RitmicaWeb.OperatorLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  alias Ritmica.{Counterparties, Identity, Organizations, SiteAddresses, Workplace}
  alias RitmicaWeb.{AdminFields, CounterpartyFields}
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
      {"internal_note", gettext("Заметка"), "textarea"}
    ]

  defp localized_cabinet_fields(),
    do: [
      {"owner_name", gettext("Имя владельца"), "text"},
      {"owner_email", gettext("Почта для входа"), "email"},
      {"branch_name", gettext("Название локации"), "text"},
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
      reports_and_payroll: gettext("Управленческие отчёты")
    ]

  defp block_description("online_booking"),
    do: gettext("Форма записи для клиентов и публичный сайт.")

  defp block_description("group_classes"),
    do: gettext("Групповые занятия, расписание и списки участников.")

  defp block_description("payments"),
    do: gettext("Приём платежей, возвраты и кассовые операции.")

  defp block_description("passes_and_gift_cards"),
    do: gettext("Продажа и учёт абонементов и подарочных сертификатов.")

  defp block_description("crm"),
    do: gettext("Клиентская база, программа лояльности и сегменты.")

  defp block_description("advertising"),
    do: gettext("Источники записей и эффективность рекламы.")

  defp block_description("reports_and_payroll"),
    do: gettext("Отчёты о работе кабинета и расчёт зарплат.")

  @impl true
  def mount(_, _, socket) do
    {:ok,
     assign(socket,
       data: nil,
       params: %{},
       toast_sequence: 0,
       branch_undo: nil,
       pending_branch_undo: nil,
       integration_undo: nil,
       toast_kind: "info",
       notice: nil,
       values: %{},
       errors: %{},
       suggested_label: nil,
       plan: nil,
       blocks:
         Enum.map(
           Organization.block_keys(),
           &{to_string(&1), Keyword.fetch!(localized_blocks(), &1)}
         ),
       finish_key: Workplace.random_token()
     )}
  end

  @impl true
  def handle_params(params, uri, socket) do
    params =
      if socket.assigns.live_action == :organization && !params["tab"] &&
           String.ends_with?(URI.parse(uri).path || "", "/site/editor"),
         do: Map.put(params, "tab", "site"),
         else: params

    {:noreply,
     socket
     |> assign(
       params: params,
       branch_undo: socket.assigns.pending_branch_undo,
       pending_branch_undo: nil,
       integration_undo: retained_integration_undo(socket.assigns.integration_undo, params),
       branch_values: %{},
       access_method: "invite",
       owner_access_form: %{},
       notice: Phoenix.Flash.get(socket.assigns.flash, :info),
       errors: %{},
       suggested_label: nil,
       plan: nil
     )
     |> clear_flash(:info)
     |> refresh()}
  end

  @impl true
  def handle_info(
        {:business_settings_saved, id},
        %{assigns: %{live_action: :organization, data: %{organization: %{id: id}}}} = socket
      ) do
    {:noreply,
     socket
     |> put_flash(:info, gettext("Настройки сохранены."))
     |> push_patch(to: organization_tab(id, "profile", socket.assigns.params))}
  end

  def handle_info({:business_settings_saved, _}, socket), do: {:noreply, socket}

  def handle_info(:workplace_access_changed, socket), do: {:noreply, refresh(socket)}

  def handle_info(
        {:expire_integration_undo, id},
        %{assigns: %{integration_undo: %{event: id}}} = socket
      ),
      do: {:noreply, assign(socket, integration_undo: nil)}

  def handle_info({:expire_integration_undo, _}, socket), do: {:noreply, socket}

  @impl true
  def handle_event(event, params, socket) do
    command(event, params, socket)
  end

  defp command("change-party", params, socket) do
    values = CounterpartyFields.update_draft(socket.assigns.values, params)
    {:noreply, assign(socket, values: values)}
  end

  defp command(
         "save-party",
         params,
         %{assigns: %{live_action: :counterparties, actor: actor}} = socket
       ) do
    case Counterparties.create(actor, params) do
      {:ok, party} ->
        {:noreply,
         push_patch(socket, to: counterparty_path(party.account_id, socket.assigns.params))}

      error ->
        outcome(assign(socket, values: Map.delete(params, "password")), error)
    end
  end

  defp command(
         "save-party",
         params,
         %{assigns: %{live_action: :counterparty, actor: actor, data: data}} = socket
       ) do
    case Counterparties.update(actor, data.party.id, params) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Сохранено."))
         |> push_patch(
           to:
             counterparty_path(
               data.party.id,
               socket.assigns.params,
               counterparty_tab_params(socket.assigns.params)
             )
         )}

      error ->
        outcome(assign(socket, values: params), error)
    end
  end

  defp command(
         event,
         params,
         %{assigns: %{live_action: action, actor: actor, data: data}} = socket
       )
       when event in ["assign-party", "revoke-party"] and action in [:counterparty, :organization] do
    {org, id} =
      case action do
        :counterparty -> {AdminFields.id(params["organization"]), data.party.id}
        :organization -> {data.organization.id, AdminFields.id(params["counterparty"])}
      end

    result =
      if event == "assign-party",
        do: Counterparties.assign_owner(actor, org, id),
        else: Counterparties.revoke(actor, org, id)

    case {action, event, result} do
      {:counterparty, "assign-party", {:ok, _}} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Компания добавлена."))
         |> push_patch(
           to: counterparty_path(id, socket.assigns.params, %{"tab" => "organizations"})
         )}

      {:counterparty, "assign-party", {:error, reason}} ->
        {:noreply, assign(socket, errors: %{"organization" => error_text(reason)})}

      {:organization, "assign-party", {:ok, _}} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Владелец добавлен."))
         |> push_patch(to: organization_tab(org, "owners", socket.assigns.params))}

      {:organization, "assign-party", {:error, reason}} ->
        {:noreply, assign(socket, errors: %{"counterparty" => error_text(reason)})}

      _ ->
        outcome(socket, result)
    end
  end

  defp command(
         "provision-owner",
         params,
         %{assigns: %{live_action: :organizations, actor: actor}} = socket
       ) do
    setup = Ritmica.Organizations.OwnerSetup
    key = socket.assigns.finish_key

    case setup.provision(actor, key, params, params["password"] || "") do
      {:ok, id} ->
        {:noreply, push_navigate(socket, to: organization_edit_path(id, %{}))}

      error ->
        outcome(
          assign(socket,
            values: Map.take(params, ["name", "owner_name", "email", "mode", "counterparty"])
          ),
          error
        )
    end
  end

  defp command("start", _, %{assigns: %{live_action: :organizations, actor: actor}} = socket) do
    case Ritmica.Organizations.start_onboarding(actor) do
      {:ok, draft} ->
        path = with_query("/admin/drafts/#{draft.id}", registry_context(socket.assigns.params))
        {:noreply, push_navigate(socket, to: path)}

      error ->
        outcome(socket, error)
    end
  end

  defp command("search", %{"q" => term}, %{assigns: %{live_action: :organizations}} = socket)
       when is_binary(term) do
    query = if term == "", do: %{}, else: %{q: String.slice(term, 0, 160)}
    {:noreply, push_patch(socket, to: with_query("/admin", query), replace: true)}
  end

  defp command(
         "switch-organization",
         %{"organization" => raw},
         %{assigns: %{live_action: :organization, data: data}} = socket
       ) do
    id = AdminFields.id(raw)

    if id != data.organization.id && Enum.any?(data.organizations, &(&1.id == id)) do
      {:noreply,
       push_navigate(socket,
         to: organization_tab(id, active_section(data.tab), socket.assigns.params)
       )}
    else
      {:noreply, socket}
    end
  end

  defp command(
         "filter-counterparties",
         params,
         %{assigns: %{live_action: :counterparties}} = socket
       ) do
    {:noreply,
     push_patch(socket, to: counterparties_path(Map.drop(params, ["page"])), replace: true)}
  end

  defp command("validate-draft", params, %{assigns: %{data: %{draft: draft}}} = socket) do
    values = draft_values(draft, params)
    result = Onboarding.validate_wizard(Map.merge(draft.data, values), min(draft.step, 3), :next)

    {:noreply,
     assign(socket,
       values: Map.merge(draft.data, values),
       access_method: access_method(params),
       suggested_label: suggest_correction(draft, result),
       errors: draft_errors(result)
     )}
  end

  defp command(
         "save",
         %{"revision" => raw} = params,
         %{assigns: %{live_action: :draft, actor: actor, data: %{draft: draft}}} = socket
       ) do
    step = min(draft.step, 3)
    values = draft_values(draft, params)

    socket =
      assign(socket, values: Map.merge(draft.data, values), access_method: access_method(params))

    if revision = AdminFields.id(raw) do
      result =
        case params["direction"] do
          "finish" when step == 3 ->
            Ritmica.Organizations.finish_wizard(
              actor,
              draft.id,
              revision,
              values,
              initial_password(params)
            )

          "next" ->
            Ritmica.Organizations.save_wizard(actor, draft.id, revision, step, :next, values)

          "back" ->
            Ritmica.Organizations.save_wizard(actor, draft.id, revision, step, :back, values)

          _ ->
            Ritmica.Organizations.save_wizard(actor, draft.id, revision, step, :stay, values)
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
         |> push_event("editor:saved", %{id: "operator-contacts"})
         |> push_patch(to: organization_tab(org.id, "site", socket.assigns.params))}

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
         "owner-access-method",
         params,
         %{assigns: %{live_action: :organization, data: %{tab: "access"}}} = socket
       ) do
    {:noreply, assign_owner_access_form(socket, params)}
  end

  defp command(
         "invite-owner",
         params,
         %{
           assigns: %{
             actor: actor,
             data: %{
               organization: org,
               tab: "access",
               invitation: nil,
               summary: %{owner_access: false}
             }
           }
         } = socket
       ) do
    result =
      case initial_password(params) do
        nil ->
          Identity.invite_first_owner(actor, org.id, params["email"], params["name"])

        password ->
          Identity.create_first_owner(actor, org.id, params["email"], params["name"], password)
      end

    editor_outcome(assign_owner_access_form(socket, params), result, "operator-invite")
  end

  defp command(
         "resend",
         %{"id" => id},
         %{assigns: %{actor: actor, data: %{organization: org}}} = socket
       ) do
    outcome(socket, Identity.resend_owner_invitation(actor, org.id, AdminFields.id(id)))
  end

  defp command(
         "toggle-block",
         %{"block" => key} = params,
         %{assigns: %{actor: actor, data: %{organization: org, tab: "blocks"}}} = socket
       ) do
    case Organizations.toggle_block(actor, org.id, key, params["enabled"] == "on") do
      {:ok, {:confirm, plan}} -> {:noreply, assign(socket, plan: plan, notice: nil)}
      result -> outcome(socket, result)
    end
  end

  defp command(
         event,
         params,
         %{assigns: %{actor: actor, data: %{organization: org, tab: "new_branch"}}} = socket
       )
       when event in ["validate-branch", "create-branch"] do
    attrs = RitmicaWeb.StudioLive.BranchSection.profile_attrs(params)
    socket = assign(socket, branch_values: params)

    if event == "validate-branch" do
      changes = Ritmica.Organizations.Branch.changeset(%Ritmica.Organizations.Branch{}, attrs)
      {:noreply, assign(socket, errors: AdminFields.errors({:error, changes}))}
    else
      case add_branch(actor, org.id, attrs) do
        {:ok, %{value: branch, token: token}} ->
          {:noreply,
           socket
           |> assign(pending_branch_undo: token)
           |> put_flash(:info, gettext("Локация создана."))
           |> push_patch(to: branch_path(org.id, branch.id, socket.assigns.params))}

        error ->
          {:noreply, updated} = outcome(socket, error)
          {:noreply, push_event(updated, "spaces:invalid", %{})}
      end
    end
  end

  defp command(
         "undo-operator-branch",
         %{"token" => token},
         %{assigns: %{branch_undo: token, actor: actor, data: %{organization: org}}} = socket
       )
       when is_binary(token) do
    socket = assign(socket, branch_undo: nil)

    case Ritmica.Undo.apply(actor, org.id, token) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Действие отменено."))
         |> push_patch(to: organization_tab(org.id, "branches", socket.assigns.params))}

      {:error, reason} ->
        {:noreply, assign(socket, notice: RitmicaWeb.AdminFields.undo_message(reason))}
    end
  end

  defp command("undo-operator-branch", _, socket), do: {:noreply, socket}

  defp command("change-blocks", _, socket), do: {:noreply, assign(socket, plan: nil, notice: nil)}

  defp command(
         "confirm-blocks",
         _,
         %{assigns: %{actor: actor, data: %{organization: org}, plan: plan}} = socket
       )
       when not is_nil(plan) do
    case Organizations.set_blocks(actor, org.id, plan.selected, plan.revision) do
      {:error, :stale_preview} ->
        refreshed_plan =
          case Organizations.toggle_block(actor, org.id, to_string(hd(plan.disabled)), false) do
            {:ok, {:confirm, current}} -> current
            _ -> nil
          end

        {:noreply,
         socket
         |> refresh()
         |> assign(
           plan: refreshed_plan,
           notice: gettext("Обязательства изменились. Проверьте обновлённые условия.")
         )}

      result ->
        outcome(assign(socket, plan: nil), result)
    end
  end

  defp command(
         "check-integration",
         %{"provider" => provider},
         %{
           assigns: %{
             live_action: :integrations,
             params: %{"configure" => provider, "tab" => "status"}
           }
         } = socket
       )
       when provider in ["regru", "dadata"] do
    result = Ritmica.PlatformIntegrations.check_saved_connection(socket.assigns.actor, provider)

    {:noreply, socket |> refresh() |> integration_check_feedback(provider, result)}
  end

  defp command("check-integration", _, socket), do: {:noreply, socket}

  defp command(
         "integration",
         %{"provider" => provider, "intent" => "check"} = params,
         %{assigns: %{live_action: :integrations, params: %{"configure" => provider}}} = socket
       )
       when provider in ["regru", "dadata"] do
    if RitmicaWeb.OperatorIntegrationFields.tab(socket.assigns.params) == "settings" do
      result =
        Ritmica.PlatformIntegrations.check_draft_connection(
          socket.assigns.actor,
          provider,
          params
        )

      {:noreply,
       socket
       |> integration_check_feedback(provider, result)
       |> update(:notice, &gettext("Проверка введённых данных: %{message}", message: &1))}
    else
      {:noreply, socket}
    end
  end

  defp command("integration", %{"intent" => "check"}, socket), do: {:noreply, socket}

  defp command(
         "integration",
         %{"provider" => provider} = params,
         %{assigns: %{live_action: :integrations, params: %{"configure" => provider}}} = socket
       )
       when provider in ["regru", "dadata"] do
    if RitmicaWeb.OperatorIntegrationFields.tab(socket.assigns.params) == "settings" do
      socket = update(socket, :toast_sequence, &(&1 + 1))

      case Ritmica.PlatformIntegrations.save_with_undo(socket.assigns.actor, provider, params) do
        {:ok, {row, receipt}} ->
          Process.send_after(self(), {:expire_integration_undo, receipt.event}, 30_000)
          socket = assign(socket, integration_undo: receipt, toast_kind: "success")
          outcome(push_event(socket, "integration:saved", %{provider: provider}), {:ok, row})

        error ->
          outcome(assign(socket, toast_kind: "error"), error)
      end
    else
      {:noreply, socket}
    end
  end

  defp command("integration", _, socket), do: {:noreply, socket}

  defp command(
         "undo-integration",
         %{"event" => id},
         %{assigns: %{integration_undo: %{event: event} = receipt}} = socket
       ) do
    if Integer.to_string(event) == id do
      result = Ritmica.PlatformIntegrations.undo_save(socket.assigns.actor, receipt)

      {kind, message} =
        case result do
          {:ok, _} -> {"success", gettext("Действие отменено.")}
          {:error, :forbidden} -> {"error", gettext("Нет доступа для отмены действия.")}
          _ -> {"info", gettext("Отмена недоступна. Настройки изменились или время истекло.")}
        end

      {:noreply,
       socket
       |> refresh()
       |> update(:toast_sequence, &(&1 + 1))
       |> assign(integration_undo: nil, toast_kind: kind, notice: message)}
    else
      {:noreply, socket}
    end
  end

  defp command("undo-integration", _, socket), do: {:noreply, socket}

  defp command("use-address-suggestion", _, %{assigns: %{suggested_label: label}} = socket)
       when is_binary(label) do
    {:noreply,
     socket
     |> assign(suggested_label: nil)
     |> update(:values, &Map.put(&1, "subdomain", label))
     |> update(:errors, &Map.delete(&1, "subdomain"))}
  end

  defp command(
         "change-subdomain",
         %{"host" => host},
         %{assigns: %{data: %{organization: org, tab: "domain"}}} = socket
       ) do
    case Ritmica.SiteAddresses.change_subdomain(socket.assigns.actor, org.id, host) do
      {:ok, _} ->
        {:noreply,
         push_patch(socket, to: organization_tab(org.id, "site", socket.assigns.params))}

      {:error, reason} ->
        {:noreply,
         assign(socket,
           values: Map.put(socket.assigns.values, "host", host),
           errors: %{"host" => Ritmica.SiteAddresses.error_message(reason)}
         )}
    end
  end

  defp command("retry", _, socket), do: {:noreply, refresh(socket)}

  defp command(_, _, socket), do: {:noreply, refresh(socket)}

  defp add_branch(actor, org, attrs) do
    Ritmica.Undo.run(actor, org, :operator_branch, nil, fn ->
      Organizations.create_branch_for_operator(actor, org, attrs)
    end)
  end

  defp draft_values(draft, params) do
    case min(draft.step, 3) do
      1 ->
        Map.take(params, ["name" | field_names(localized_contact_fields())])

      2 ->
        Map.take(params, field_names(localized_cabinet_fields()))

      3 ->
        %{
          "blocks" => Map.get(params, "blocks", []),
          "subdomain" =>
            Map.get(
              params,
              "subdomain",
              draft.data["subdomain"] || SiteAddresses.suggest_subdomain(draft.data["name"])
            )
        }
    end
  end

  defp initial_draft_values(%{step: step, organization_id: nil, data: data}) when step >= 3 do
    Map.put_new_lazy(data, "subdomain", fn -> SiteAddresses.suggest_subdomain(data["name"]) end)
  end

  defp initial_draft_values(draft), do: draft.data

  defp draft_errors({:error, {:subdomain, reason}}),
    do: %{"subdomain" => SiteAddresses.error_message(reason)}

  defp draft_errors(result), do: AdminFields.errors(result)

  defp suggest_correction(draft, {:error, {:subdomain, _}}),
    do: SiteAddresses.suggest_subdomain(draft.data["name"])

  defp suggest_correction(_, _), do: nil

  defp field_names(fields), do: Enum.map(fields, &elem(&1, 0))

  defp assign_owner_access_form(socket, params) do
    assign(socket,
      access_method: access_method(params),
      owner_access_form: Map.take(params, ["name", "email"])
    )
  end

  defp access_method(%{"access_method" => "password"}), do: "password"
  defp access_method(_), do: "invite"

  defp initial_password(%{"access_method" => "password"} = params), do: params["password"] || ""
  defp initial_password(_), do: nil

  defp refresh(socket) do
    case load(socket.assigns.actor, socket.assigns.live_action, socket.assigns.params) do
      {:ok, data} -> assign(socket, data: data, values: data[:values] || %{})
      _ -> assign(socket, data: nil, notice: gettext("Объект недоступен."))
    end
  end

  defp load(actor, :integrations, _) do
    with {:ok, states} <- Ritmica.PlatformIntegrations.connection_states(actor),
         do: {:ok, %{states: states}}
  end

  defp load(actor, :organizations, params) do
    with {:ok, page} <- Organizations.operator_page(actor, search_term(params), params["page"]),
         {:ok, parties} <-
           if(params["owner_setup"] == "1", do: Counterparties.directory(actor), else: {:ok, []}),
         do: {:ok, %{orgs: page.rows, page: page, parties: parties}}
  end

  defp load(actor, :counterparties, params) do
    filters = counterparty_filters(params)

    with {:ok, page} <- Counterparties.directory_page(actor, params["page"], filters),
         {:ok, orgs} <- Counterparties.organization_options(actor) do
      {:ok,
       %{
         parties: page.rows,
         page: page,
         filter_orgs: orgs,
         filters: filters,
         values: %{"owner_kind" => "individual"}
       }}
    end
  end

  defp load(actor, :counterparty, %{"id" => raw} = params) do
    with {:ok, id} <- id_param(raw),
         {:ok, party} <- Counterparties.lookup(actor, id),
         {:ok, directory} <- load(actor, :counterparties, params) do
      values =
        Map.new(Ritmica.Counterparties.__schema__(:fields), fn key ->
          {Atom.to_string(key), Map.fetch!(party.profile, key)}
        end)

      tab = counterparty_tab(params)

      {:ok,
       Map.merge(directory, %{
         party: party,
         tab: tab,
         editing: tab != "organizations" && params["edit"] == "1",
         orgs: unassigned(directory.filter_orgs, party.organizations),
         values: Map.put(values, "name", party.name)
       })}
    end
  end

  defp load(actor, :draft, %{"id" => id}) do
    with {:ok, id} <- id_param(id),
         {:ok, draft} <- Ritmica.Organizations.onboarding(actor, id),
         do: {:ok, %{draft: draft, values: initial_draft_values(draft)}}
  end

  defp load(actor, :organization, %{"id" => raw} = params) do
    with id when is_integer(id) <- AdminFields.id(raw),
         {:ok, org} <- Organizations.get_for_operator(actor, id),
         {:ok, organizations} <- Organizations.list_for_operator(actor),
         {:ok, settings} <- Ritmica.Organizations.owner_details(actor, id),
         {:ok, parties} <-
           if(params["tab"] in ["owners", "add_owner"],
             do: Counterparties.directory(actor),
             else: {:ok, []}
           ),
         {:ok, [summary]} <- Organizations.operator_registry(actor, id),
         {:ok, page} <-
           Organizations.branch_page(actor, id, params["page"], AdminFields.id(params["branch"])),
         {:ok, invite} <- Identity.owner_invitation(actor, id),
         {:ok, addresses} <- Ritmica.SiteAddresses.list(actor, id) do
      card =
        case Organizations.get_onboarding_card(actor, id) do
          {:ok, card} -> card
          {:error, :not_found} -> nil
        end

      values =
        Map.new(localized_contact_fields(), fn {key, _, _} ->
          {key, card && Map.fetch!(card, String.to_existing_atom(key))}
        end)

      owner_setup? = !summary.owner_access && !match?(%{accepted: true}, invite)
      requested_tab = organization_tab(params)

      tab =
        if org.mode == :master && requested_tab in ["branches", "new_branch"],
          do: "profile",
          else: requested_tab

      primary = Enum.find(addresses, & &1.primary)

      permanent = Enum.find(addresses, & &1.permanent)

      target =
        Enum.find(
          addresses,
          &(&1.host == "#{org.requested_site_slug}.#{Ritmica.SiteAddresses.public_domain()}")
        )

      address = target || primary || List.last(addresses)

      {:ok,
       %{
         organization: org,
         organizations: Enum.sort_by(organizations, &{String.downcase(&1.name), &1.id}),
         editing: tab == "profile" && params["edit"] == "1",
         summary: summary,
         settings: settings,
         parties: unassigned(parties, settings.owners),
         address: address,
         primary: primary,
         permanent: permanent,
         branches: page.rows,
         page: page,
         branch: page.selected,
         invitation: invite,
         owner_setup?: owner_setup?,
         values: Map.put(values, "name", org.name),
         card: card,
         card_revision: if(card, do: Ritmica.Revision.of(card), else: "new"),
         tab: if(tab == "access" && !owner_setup?, do: "owners", else: tab)
       }}
    else
      _ -> {:error, :not_found}
    end
  end

  defp organization_tab(%{"tab" => tab})
       when tab in ~w(contacts access owners add_owner blocks domain branches new_branch profile site),
       do: tab

  defp organization_tab(_), do: "profile"

  defp active_section(tab) when tab in ~w(owners add_owner access), do: "owners"
  defp active_section("new_branch"), do: "branches"
  defp active_section(tab) when tab in ~w(contacts domain), do: "site"
  defp active_section(tab), do: tab

  defp unassigned(rows, assigned) do
    ids = MapSet.new(assigned, & &1.id)
    Enum.reject(rows, &MapSet.member?(ids, &1.id))
  end

  defp editor_outcome(socket, result, id) do
    event = if match?({:ok, _}, result), do: "editor:saved", else: "editor:invalid"
    outcome(push_event(socket, event, %{id: id}), result)
  end

  defp integration_check_feedback(socket, provider, result) do
    socket
    |> update(:toast_sequence, &(&1 + 1))
    |> assign(
      notice: RitmicaWeb.OperatorIntegrationFields.check_message(provider, result),
      toast_kind: if(result == :ok, do: "success", else: "error")
    )
  end

  defp retained_integration_undo(%{provider: provider} = receipt, %{"configure" => provider}),
    do: receipt

  defp retained_integration_undo(_, _), do: nil

  defp outcome(socket, {:ok, _}),
    do:
      {:noreply,
       socket
       |> refresh()
       |> assign(notice: gettext("Сохранено."), errors: %{}, plan: nil)}

  defp outcome(socket, {:error, {:subdomain, reason}}), do: outcome(socket, {:error, reason})

  defp outcome(socket, {:error, reason})
       when reason in [:invalid_address, :reserved_address, :address_unavailable] do
    {:noreply,
     assign(socket,
       notice: nil,
       suggested_label: SiteAddresses.suggest_subdomain(socket.assigns.data.draft.data["name"]),
       errors: %{"subdomain" => Ritmica.SiteAddresses.error_message(reason)}
     )}
  end

  defp outcome(socket, {:error, :weak_password}) do
    message = gettext("Начальный пароль должен содержать минимум 12 символов.")
    {:noreply, assign(socket, notice: nil, errors: %{"password" => message})}
  end

  defp outcome(socket, {:error, reason} = error),
    do: {:noreply, assign(socket, notice: error_text(reason), errors: AdminFields.errors(error))}

  defp error_text(:stale_editor), do: gettext("Данные изменились. Откройте актуальную версию.")

  defp error_text({:stale, _}), do: gettext("Данные изменились. Откройте актуальную версию.")

  defp error_text(:invalid_settings),
    do: gettext("Заполните все поля и проверьте настройку серверного ключа шифрования.")

  defp error_text(:idempotency_conflict),
    do: gettext("Кабинет уже создан по этому подтверждению. Откройте актуальную версию.")

  defp error_text(:role_conflict),
    do: gettext("У пользователя уже есть другая роль в этой компании.")

  defp error_text(:already_invited),
    do: gettext("У компании уже есть владелец или приглашение.")

  defp error_text(_), do: gettext("Проверьте данные операции.")

  defp id_param(value) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> {:error, :invalid_input}
    end
  end

  defp id_param(_), do: {:error, :invalid_input}

  defp delivery_status("pending"), do: gettext("В очереди")
  defp delivery_status("sending"), do: gettext("В обработке")
  defp delivery_status("accepted"), do: gettext("Письмо передано почтовому провайдеру")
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
    case search_term(%{"q" => params["return_q"]}) do
      "" -> base
      term -> with_query(base, %{"q" => term})
    end
  end

  defp registry_context(params) do
    case search_term(params) do
      "" -> %{}
      term -> %{"return_q" => term}
    end
  end

  defp branch_path(org, branch, params),
    do:
      with_query(
        "/admin/companies/#{org}",
        Map.merge(Map.take(params, ["return_q"]), %{"tab" => "branches", "branch" => branch})
      )

  defp organization_tab(id, tab, params) do
    query = params |> Map.take(["return_q"]) |> Map.put("tab", tab)
    with_query("/admin/companies/#{id}", query)
  end

  defp organization_edit_path(id, params) do
    query = params |> Map.take(["return_q"]) |> Map.merge(%{"tab" => "profile", "edit" => "1"})
    with_query("/admin/companies/#{id}", query)
  end

  defp counterparties_path(params, query \\ %{}) do
    with_query("/admin/counterparties", Map.merge(counterparties_list_params(params), query))
  end

  defp counterparty_path(id, params, query \\ %{}) do
    origin = if params["from"] in ~w(edit view), do: %{"from" => params["from"]}, else: %{}

    with_query(
      "/admin/counterparties/#{id}",
      params |> counterparties_list_params() |> Map.merge(origin) |> Map.merge(query)
    )
  end

  defp counterparty_tab(params) do
    if params["tab"] in ~w(business organizations), do: params["tab"], else: "data"
  end

  defp counterparty_trigger(id, params) do
    action = if params["from"] in ~w(edit view), do: params["from"], else: "open"
    "#{action}-counterparty-#{id}"
  end

  defp counterparty_tabs(data) do
    tabs = [
      {"data", gettext("Основные данные")},
      {"business", gettext("Бизнес-реквизиты")},
      {"organizations", gettext("Компании")}
    ]

    if data.editing, do: [List.keyfind(tabs, data.tab, 0)], else: tabs
  end

  defp counterparty_tab_params(params), do: %{"tab" => counterparty_tab(params)}

  defp counterparty_filters(params) do
    organization =
      case params["organization"] do
        "unassigned" ->
          "unassigned"

        raw ->
          case id_param(raw) do
            {:ok, id} -> to_string(id)
            _ -> ""
          end
      end

    %{"q" => search_term(params), "organization" => organization}
  end

  defp counterparties_list_params(params) do
    filters =
      params
      |> counterparty_filters()
      |> Map.reject(fn {_, value} -> value == "" end)

    case Ritmica.ListPage.number(params["page"]) do
      1 -> filters
      page -> Map.put(filters, "page", page)
    end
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
