defmodule RitmicaWeb.StudioLive do
  @moduledoc false
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [field: 1, options: 1, id: 1]

  alias Ritmica.{
    Access,
    Catalog,
    Identity,
    Organizations,
    Payments,
    Scheduling,
    ShiftCancellations,
    Workplace
  }

  alias Ritmica.Catalog.{Category, Offering, Performer, Service}
  alias Ritmica.Organizations.Branch
  alias Ritmica.Scheduling.Rule
  alias RitmicaWeb.{AdminFields, WorkplaceLayout}

  @sections [
    {"branches", "Организация и филиалы"},
    {"team", "Команда"},
    {"services", "Услуги"},
    {"schedule", "Расписание"},
    {"rules", "Правила записи"}
  ]
  @branch_fields [
    {"name", "Название", "text"},
    {"time_zone", "Часовой пояс IANA", "text"},
    {"address", "Адрес", "text"}
  ]
  @rule_fields [
    {"booking_step_minutes", "Шаг начала, мин", "number"},
    {"booking_horizon_days", "Горизонт записи, дней", "number"},
    {"booking_notice_minutes", "Минимум до начала, мин", "number"},
    {"cancellation_notice_minutes", "Минимум до самостоятельной отмены, мин", "number"}
  ]
  @service_fields [
    {"name", "Название", "text"},
    {"duration_minutes", "Длительность, мин", "number"},
    {"buffer_before_minutes", "Буфер до, мин", "number"},
    {"buffer_after_minutes", "Буфер после, мин", "number"}
  ]
  @weekdays ["Понедельник", "Вторник", "Среда", "Четверг", "Пятница", "Суббота", "Воскресенье"]
  @permissions [
    {"view_contacts", "Просматривать контакты"},
    {"manage_notifications", "Настраивать служебные уведомления"},
    {"refund_payments", "Оформлять ручные возвраты"},
    {"cancel_in_bulk", "Снимать занятые смены и отменять занятия целиком"}
  ]

  def sections(%{role: :owner}), do: @sections
  def sections(%{role: :admin}), do: [{"schedule", "Расписание"}]
  def sections(_), do: []

  def path(org, section, branch, params \\ %{}) do
    query = if branch, do: Map.put(params, "branch", branch), else: params

    "/admin/organizations/#{org}/settings/#{section}" <>
      if(map_size(query) > 0, do: "?" <> URI.encode_query(query), else: "")
  end

  @impl true
  def mount(_, session, socket) do
    peer = if connected?(socket), do: get_connect_info(socket, :peer_data)

    {:ok,
     assign(socket,
       browser: session["workplace_browser"],
       ip: peer && peer.address,
       zones: AdminFields.zones(),
       status: nil,
       next_notice: nil,
       form_errors: %{},
       form_values: %{},
       preview: nil,
       challenge: nil,
       availability: nil,
       data: nil
     )}
  end

  @impl true
  def handle_params(params, _, socket) do
    {:noreply,
     socket
     |> assign(
       params: params,
       status: socket.assigns.next_notice,
       next_notice: nil,
       preview: nil,
       challenge: nil,
       availability: nil,
       form_errors: %{},
       form_values: %{}
     )
     |> refresh()}
  end

  @impl true
  def handle_info(:workplace_access_changed, socket) do
    {:noreply, socket |> assign(preview: nil, challenge: nil, availability: nil) |> refresh()}
  end

  @impl true
  def handle_event(event, params, socket) do
    cond do
      not authenticated?(socket) -> {:noreply, redirect(socket, to: "/admin/sign-in")}
      is_nil(socket.assigns.data) and event != "retry" -> {:noreply, refresh(socket)}
      true -> command(event, params, socket)
    end
  end

  defp authenticated?(socket) do
    %{actor: actor, work_token: token} = socket.assigns
    match?({:ok, %{account_id: ^actor}}, Workplace.authenticate(token, "staff"))
  end

  defp refresh(socket) do
    if authenticated?(socket) do
      case load(socket.assigns.actor, socket.assigns.params) do
        {:ok, data} ->
          preview = data[:saved_preview]

          challenge =
            if preview && socket.assigns.preview && preview.id == socket.assigns.preview.id,
              do: socket.assigns.challenge

          assign(socket, data: data, preview: preview, challenge: challenge)

        {:error, reason} ->
          assign(socket,
            data: nil,
            preview: nil,
            challenge: nil,
            availability: nil,
            status: error_message(reason)
          )
      end
    else
      socket |> assign(data: nil) |> redirect(to: "/admin/sign-in")
    end
  end

  defp load(actor, %{"org" => raw, "section" => section} = params) do
    org_id = id(raw)

    with {:ok, orgs} <- Organizations.list_for_account(actor),
         %{id: ^org_id} = org <- Enum.find(orgs, &(&1.id == org_id)),
         true <- List.keymember?(sections(org), section, 0),
         {:ok, branches} <- Organizations.list_branches(actor, org_id),
         {:ok, branch} <- choose(branches, params["branch"]),
         {:ok, details} <- load_section(actor, org_id, section, branch, params) do
      {:ok, Map.merge(details, %{org: org, section: section, branches: branches, branch: branch})}
    else
      {:error, _} = error -> error
      _ -> {:error, :forbidden}
    end
  end

  defp choose(items, nil), do: {:ok, List.first(items)}
  defp choose(items, raw), do: Access.found(Enum.find(items, &(&1.id == id(raw))))

  defp load_section(actor, org, "team", _, _) do
    with {:ok, team} <- Identity.team(actor, org),
         {:ok, performers} <- Catalog.list_performers(actor, org),
         {:ok, assignments} <- Catalog.performer_assignments(actor, org) do
      {:ok, Map.merge(team, %{performers: performers, assignments: assignments})}
    end
  end

  defp load_section(actor, org, "services", branch, params) do
    with {:ok, categories} <- Catalog.list_categories(actor, org),
         {:ok, services} <- Catalog.list_services(actor, org),
         {:ok, performers} <- Catalog.branch_performers(actor, org, branch && branch.id),
         {:ok, offerings} <- Catalog.list_offerings(actor, org, branch && branch.id) do
      category = id(params["category"])
      query = search(params["q"])

      filtered =
        Enum.filter(services, fn service ->
          (is_nil(category) or category == service.category_id) and
            String.contains?(String.downcase(service.name), String.downcase(query))
        end)

      {:ok,
       %{
         categories: categories,
         services: services,
         filtered: filtered,
         performers: performers,
         offerings: offerings,
         category: category,
         query: query
       }}
    end
  end

  defp load_section(actor, org, "schedule", branch, params) do
    with {:ok, performers} <- Catalog.branch_performers(actor, org, branch && branch.id),
         {:ok, performer} <- choose(performers, params["performer"]),
         {:ok, rules} <- load_rules(actor, org, branch, performer),
         {:ok, offerings} <- Catalog.list_offerings(actor, org, branch && branch.id),
         {:ok, services} <- Catalog.branch_services(actor, org, branch.id),
         {:ok, can_cancel} <-
           Access.run(actor, org, :member, &{:ok, Access.bulk_cancellation?(&1)}) do
      day = selected_day(params["day"], branch)

      with {:ok, saved_preview, progress} <-
             load_operation(actor, org, branch, performer, day, params["operation"]) do
        {:ok,
         %{
           performers: performers,
           performer: performer,
           rules: rules,
           day: day,
           offerings: offerings,
           availability_services: services,
           can_cancel: can_cancel,
           progress: progress,
           saved_preview: saved_preview
         }}
      end
    end
  end

  defp load_section(actor, org, "rules", _, _) do
    case Payments.cancellation_policies(actor, org) do
      {:ok, policies} -> {:ok, %{payment_policies: policies}}
      {:error, :block_disabled} -> {:ok, %{payment_policies: []}}
      error -> error
    end
  end

  defp load_section(_, _, _, _, _), do: {:ok, %{}}

  defp load_rules(_, _, _, nil), do: {:ok, []}

  defp load_rules(actor, org, branch, performer),
    do: Scheduling.list_rules(actor, org, branch.id, performer.id)

  defp selected_day(raw, branch) do
    case Date.from_iso8601(search(raw)) do
      {:ok, %Date{year: year} = day} when year in 1900..2199 -> day
      _ -> Scheduling.Calendar.local_date(DateTime.utc_now(), branch)
    end
  end

  defp load_operation(_, _, _, _, _, nil), do: {:ok, nil, nil}

  defp load_operation(actor, org, branch, performer, day, raw) do
    with %{id: performer_id} <- performer,
         value when is_integer(value) <- id(raw),
         {:ok, %{cancellation: operation} = result} <-
           ShiftCancellations.progress(actor, org, value),
         true <-
           operation.branch_id == branch.id and operation.session_id == nil and
             operation.performer_id == performer_id and operation.day == day do
      case operation do
        %{status: :preview, actor_id: ^actor} -> {:ok, operation, nil}
        %{status: :preview} -> {:error, :not_found}
        _ -> {:ok, nil, result}
      end
    else
      _ -> {:error, :not_found}
    end
  end

  defp schedule_path(data, extra \\ %{}) do
    params = Map.merge(%{"day" => data.day, "performer" => data.performer.id}, extra)
    path(data.org.id, "schedule", data.branch.id, params)
  end

  defp command("retry", _, socket), do: {:noreply, socket |> assign(status: nil) |> refresh()}

  defp command("filters", params, %{assigns: %{data: data}} = socket) do
    branch = id(params["branch"]) || (data.branch && data.branch.id)

    query =
      case data.section do
        "schedule" ->
          day = search(params["day"])
          performer = id(params["performer"])

          %{
            "day" => day,
            "performer" => if(data.branch && branch == data.branch.id, do: performer)
          }
          |> Map.reject(fn {_, value} -> value in [nil, ""] end)

        "services" ->
          %{"q" => search(params["q"]), "category" => id(params["category"]) || ""}

        _ ->
          %{}
      end

    {:noreply,
     push_patch(socket, to: path(data.org.id, data.section, branch, query), replace: true)}
  end

  defp command("validate", %{"editor" => editor} = params, socket) do
    changeset = changeset(editor, params, socket.assigns.data)
    errors = if changeset, do: AdminFields.errors({:error, changeset}), else: %{}
    {:noreply, put_form(socket, editor, params, errors)}
  end

  defp command("save", %{"editor" => editor} = params, socket) do
    %{data: data, actor: actor} = socket.assigns

    result =
      case Organizations.list_for_account(actor) do
        {:ok, orgs} ->
          case Enum.find(orgs, &(&1.id == data.org.id)) do
            %{role: role} = org when role in [:owner, :admin] ->
              write(editor, params, %{data | org: org}, actor)

            _ ->
              {:error, :forbidden}
          end

        error ->
          error
      end

    editor_id = "editor-#{editor}-#{id(params["record_id"]) || "new"}"

    case result do
      {:ok, _} ->
        {:noreply,
         socket
         |> push_event("admin:saved", %{id: editor_id})
         |> clear_form(editor)
         |> assign(status: "Сохранено.", preview: nil, challenge: nil, availability: nil)
         |> refresh()}

      {:error, reason} ->
        socket = put_form(socket, editor, params, AdminFields.errors(result))

        {:noreply,
         socket
         |> assign(status: error_message(reason))
         |> push_event("admin:invalid", %{id: editor_id})}
    end
  end

  defp command(
         "availability",
         %{"service" => raw},
         %{assigns: %{actor: actor, data: %{section: "schedule", performer: performer} = data}} =
           socket
       )
       when not is_nil(performer) do
    case Scheduling.availability(
           actor,
           data.org.id,
           data.branch.id,
           id(raw),
           data.day,
           performer.id
         ) do
      {:ok, result} ->
        {:noreply, assign(socket, availability: result.slots, status: nil)}

      {:error, reason} ->
        {:noreply, assign(socket, availability: nil, status: error_message(reason))}
    end
  end

  defp command(
         "preview-shift",
         _,
         %{assigns: %{actor: actor, data: %{section: "schedule", performer: performer} = data}} =
           socket
       )
       when not is_nil(performer) do
    show_preview(
      assign(socket, status: nil),
      ShiftCancellations.preview(actor, data.org.id, data.branch.id, performer.id, data.day)
    )
  end

  defp command(
         "dismiss-preview",
         _,
         %{assigns: %{data: %{section: "schedule", performer: performer} = data}} = socket
       )
       when not is_nil(performer),
       do: {:noreply, push_patch(socket, to: schedule_path(data), replace: true)}

  defp command(
         "request-shift-code",
         _,
         %{assigns: %{actor: actor, browser: browser, ip: ip, data: data, preview: preview}} =
           socket
       )
       when not is_nil(preview) do
    case ShiftCancellations.request_code(
           actor,
           data.org.id,
           preview.id,
           preview.digest,
           browser,
           ip
         ) do
      {:ok, challenge} ->
        {:noreply,
         assign(socket, challenge: challenge, status: "Код отправлен на рабочую почту.")}

      {:error, :stale_preview} ->
        recalculate(socket)

      {:error, reason} ->
        {:noreply, assign(socket, status: error_message(reason))}
    end
  end

  defp command(
         "confirm-shift",
         %{"phrase" => phrase, "code" => code},
         %{
           assigns: %{
             actor: actor,
             browser: browser,
             data: data,
             preview: preview,
             challenge: challenge
           }
         } = socket
       )
       when not is_nil(preview) and not is_nil(challenge) and is_binary(phrase) do
    with true <- String.trim(phrase) == cancel_phrase(preview),
         {:ok, proof} <-
           ShiftCancellations.confirm_code(
             actor,
             data.org.id,
             preview.id,
             preview.digest,
             browser,
             challenge,
             code
           ),
         {:ok, result} <-
           ShiftCancellations.confirm(actor, data.org.id, preview.id, preview.digest, proof) do
      {:noreply, push_patch(socket, to: schedule_path(data, %{"operation" => result.id}))}
    else
      false -> {:noreply, assign(socket, status: "Введите фразу из расчёта.")}
      {:error, :stale_preview} -> recalculate(socket)
      {:error, reason} -> {:noreply, assign(socket, status: error_message(reason))}
    end
  end

  defp command(_, _, socket), do: {:noreply, refresh(socket)}

  defp recalculate(%{assigns: %{actor: actor, data: data}} = socket) do
    notice = "Состав смены изменился. Проверьте новый расчёт и запросите новый код."

    result =
      ShiftCancellations.preview(actor, data.org.id, data.branch.id, data.performer.id, data.day)

    show_preview(assign(socket, status: notice), result)
  end

  defp show_preview(%{assigns: %{data: data}} = socket, {:ok, preview}) do
    {:noreply,
     socket
     |> assign(next_notice: socket.assigns.status)
     |> push_patch(to: schedule_path(data, %{"operation" => preview.id}), replace: true)}
  end

  defp show_preview(socket, {:error, reason}),
    do: {:noreply, assign(socket, preview: nil, challenge: nil, status: error_message(reason))}

  defp write(
         "organization",
         params,
         %{section: "branches", org: %{role: :owner, id: org}},
         actor
       ),
       do: Organizations.update_name(actor, org, Map.take(params, ["name"]))

  defp write("branch", params, %{section: "branches", org: %{role: :owner, id: org}}, actor) do
    attrs = Map.take(params, ~w(name address time_zone))

    if value = id(params["record_id"]),
      do: Organizations.update_branch(actor, org, value, attrs),
      else: Organizations.create_branch(actor, org, attrs)
  end

  defp write(
         "booking-rules",
         params,
         %{section: "rules", org: %{role: :owner, id: org}, branch: branch},
         actor
       ),
       do:
         Organizations.update_branch(
           actor,
           org,
           branch.id,
           Map.take(params, Enum.map(@rule_fields, &elem(&1, 0)))
         )

  defp write("payment-policy", params, %{section: "rules", org: %{role: :owner, id: org}}, actor) do
    if value = id(params["record_id"]),
      do: Payments.update_cancellation_policy(actor, org, value, params),
      else: {:error, :not_found}
  end

  defp write("performer", params, %{section: "team", org: %{role: :owner, id: org}}, actor) do
    attrs = Map.take(params, ["name"])

    if value = id(params["record_id"]),
      do: Catalog.update_performer(actor, org, value, attrs),
      else: Catalog.create_performer(actor, org, attrs)
  end

  defp write(
         "assign",
         params,
         %{section: "team", org: %{role: :owner, id: org}, branch: branch},
         actor
       ),
       do: Catalog.assign_performer(actor, org, branch.id, id(params["performer_id"]))

  defp write("invite", params, %{section: "team", org: %{role: :owner, id: org}}, actor) do
    case params["role"] do
      "owner" ->
        Identity.invite_staff(actor, org, params["email"], params["name"], :owner, [])

      "admin" ->
        Identity.invite_staff(
          actor,
          org,
          params["email"],
          params["name"],
          :admin,
          branch_ids(params)
        )

      "performer" ->
        case id(params["performer_id"]) do
          nil ->
            {:error, {:invalid_field, :performer_id}}

          performer ->
            Identity.invite_staff(
              actor,
              org,
              params["email"],
              params["name"],
              :performer,
              branch_ids(params),
              performer_id: performer
            )
        end

      _ ->
        {:error, :invalid_invitation}
    end
  end

  defp write(
         "access",
         params,
         %{section: "team", org: %{role: :owner, id: org} = organization},
         actor
       ) do
    fields =
      if :payments in organization.enabled_blocks,
        do: @permissions,
        else: Enum.reject(@permissions, &(elem(&1, 0) == "refund_payments"))

    attrs = Map.new(fields, fn {key, _} -> {key, params[key] == "true"} end)

    if value = id(params["record_id"]),
      do: Identity.update_member_access(actor, org, value, branch_ids(params), attrs),
      else: {:error, :not_found}
  end

  defp write(
         "revoke-member",
         %{"record_id" => raw},
         %{section: "team", org: %{role: :owner, id: org}},
         actor
       ) do
    if value = id(raw), do: Identity.revoke_member(actor, org, value), else: {:error, :not_found}
  end

  defp write(
         "revoke-invitation",
         %{"record_id" => raw},
         %{section: "team", org: %{role: :owner, id: org}},
         actor
       ) do
    if value = id(raw),
      do: Identity.revoke_invitation(actor, org, value),
      else: {:error, :not_found}
  end

  defp write("category", params, %{section: "services", org: %{role: :owner, id: org}}, actor) do
    attrs = Map.take(params, ["name"])

    if value = id(params["record_id"]),
      do: Catalog.update_category(actor, org, value, attrs),
      else: Catalog.create_category(actor, org, attrs)
  end

  defp write("service", params, %{section: "services", org: %{role: :owner, id: org}}, actor) do
    attrs = Map.take(params, ["category_id" | Enum.map(@service_fields, &elem(&1, 0))])

    if value = id(params["record_id"]),
      do: Catalog.update_service(actor, org, value, attrs),
      else: Catalog.create_service(actor, org, attrs)
  end

  defp write(
         "offering",
         params,
         %{section: "services", org: %{role: :owner, id: org} = organization, branch: branch},
         actor
       ) do
    with {:ok, price} <- price_minor(params["price"]),
         performer when is_integer(performer) <- id(params["performer_id"]),
         service when is_integer(service) <- id(params["service_id"]) do
      Catalog.put_offering(actor, org, branch.id, performer, service, %{
        currency: params["currency"],
        price_minor: price,
        public: :online_booking in organization.enabled_blocks and params["public"] == "true"
      })
    else
      nil -> {:error, :invalid_selection}
      error -> error
    end
  end

  defp write(
         "schedule-rule",
         params,
         %{
           section: "schedule",
           org: %{role: role, id: org},
           branch: branch,
           performer: performer
         },
         actor
       )
       when role in [:owner, :admin] and not is_nil(performer) do
    attrs = Map.take(params, ~w(kind starts_at ends_at day weekday))
    Scheduling.save_rule(actor, org, branch.id, performer.id, attrs, id(params["record_id"]))
  end

  defp write(_, _, _, _), do: {:error, :forbidden}

  defp changeset("branch", params, data),
    do: Branch.changeset(record(data.branches, params) || %Branch{}, params)

  defp changeset("booking-rules", params, %{branch: %Branch{} = branch}),
    do: Branch.changeset(branch, params)

  defp changeset("payment-policy", params, %{payment_policies: policies}) do
    if policy = record(Enum.map(policies, &elem(&1, 0)), params),
      do: Payments.cancellation_changeset(policy, params)
  end

  defp changeset("category", params, %{categories: rows}),
    do: Category.changeset(record(rows, params) || %Category{}, params)

  defp changeset("service", params, %{services: rows}),
    do: Service.changeset(record(rows, params) || %Service{}, params)

  defp changeset("performer", params, %{performers: rows}),
    do: Performer.changeset(record(rows, params) || %Performer{}, params)

  defp changeset("schedule-rule", params, %{rules: rows}),
    do: Rule.changeset(record(rows, params) || %Rule{}, params)

  defp changeset("offering", params, _) do
    minor =
      case price_minor(params["price"]) do
        {:ok, value} -> value
        _ -> nil
      end

    Offering.changeset(%Offering{}, Map.put(params, "price_minor", minor))
  end

  defp changeset(_, _, _), do: nil

  defp record(rows, params), do: Enum.find(rows, &(&1.id == id(params["record_id"])))

  defp branch_ids(%{"branch_ids" => ids}) when is_list(ids),
    do: ids |> Enum.reject(&(&1 == "")) |> Enum.map(&id/1)

  defp branch_ids(_), do: []

  defp price_minor(value) when is_binary(value) and byte_size(value) <= 22 do
    case Regex.run(~r/\A(\d+)(?:[.,](\d{1,2}))?\z/, String.trim(value)) do
      [_, whole, decimals] ->
        {:ok,
         String.to_integer(whole) * 100 + String.to_integer(String.pad_trailing(decimals, 2, "0"))}

      [_, whole] ->
        {:ok, String.to_integer(whole) * 100}

      _ ->
        {:error, {:invalid_field, :price}}
    end
  end

  defp price_minor(_), do: {:error, {:invalid_field, :price}}

  defp search(text) when is_binary(text), do: String.slice(text, 0, 160)
  defp search(_), do: ""

  defp form_key(editor, params), do: {editor, id(params["record_id"])}

  defp put_form(socket, editor, params, errors) do
    key = form_key(editor, params)

    assign(socket,
      form_values: Map.put(socket.assigns.form_values, key, params),
      form_errors: Map.put(socket.assigns.form_errors, key, errors)
    )
  end

  defp clear_form(socket, editor) do
    assign(socket,
      form_values:
        Map.reject(socket.assigns.form_values, fn {{name, _}, _} -> name == editor end),
      form_errors: Map.reject(socket.assigns.form_errors, fn {{name, _}, _} -> name == editor end)
    )
  end

  defp error_message(:forbidden), do: "Нет доступа к разделу или операции."
  defp error_message(:not_found), do: "Выбранный объект недоступен."
  defp error_message(:invalid_code), do: "Проверьте код или запросите новый."
  defp error_message(:rate_limited), do: "Повторите запрос позже."

  defp error_message(:strong_confirmation_required),
    do: "Для снятия смены нужен код из рабочей почты."

  defp error_message(:invalid_branch_grants), do: "Выберите филиалы для этой роли."

  defp error_message(:performer_already_invited),
    do: "Для этой карточки уже есть действующее приглашение."

  defp error_message(:performer_already_linked),
    do: "У этого исполнителя уже связан другой аккаунт."

  defp error_message(:already_member), do: "У получателя уже есть доступ."
  defp error_message(:invalid_email), do: "Проверьте рабочий email."

  defp error_message(:cross_branch_reservation),
    do: "В расчёт входит бронь из филиала вне ваших полномочий."

  defp error_message(_), do: "Проверьте данные операции."

  defp cancel_phrase(preview) do
    total = preview.summary["visit_count"] + preview.summary["participant_count"]
    "Снять смену: #{total}"
  end

  attr(:editor, :string, required: true)
  attr(:record, :any, default: nil)
  attr(:values, :map, required: true)
  attr(:errors, :map, required: true)
  attr(:button, :string, default: "Сохранить")
  slot(:inner_block, required: true)

  defp editor(assigns) do
    key = {assigns.editor, assigns.record && assigns.record.id}
    values = Map.get(assigns.values, key, %{})
    errors = Map.get(assigns.errors, key, %{})
    assigns = assign(assigns, values: values, errors: errors, key: elem(key, 1))

    ~H"""
    <form id={"editor-#{@editor}-#{@key || "new"}"} phx-change="validate" phx-submit="save" data-admin-editor class="admin-stack" novalidate>
      <input type="hidden" name="editor" value={@editor} />
      <input :if={@key} type="hidden" name="record_id" value={@key} />
      {render_slot(@inner_block, {@values, @errors})}
      <SaladUI.Button.button class="work-button work-primary" phx-disable-with="Сохраняем…">{@button}</SaladUI.Button.button>
    </form>
    """
  end

  defp val(values, row, key) do
    Map.get_lazy(values, key, fn ->
      if row, do: Map.get(row, String.to_existing_atom(key))
    end)
  end

  defp create_action(%{section: "branches"}), do: [{"Добавить филиал", "detail-branch-new"}]
  defp create_action(%{section: "team"}), do: [{"Добавить исполнителя", "detail-performer-new"}]

  defp create_action(%{section: "services", categories: []}),
    do: [{"Добавить категорию", "detail-category-new"}]

  defp create_action(%{section: "services"}), do: [{"Добавить услугу", "detail-service-new"}]
  defp create_action(_), do: []

  defp title(section), do: List.keyfind(@sections, section, 0) |> elem(1)
  defp row_name(rows, id), do: Enum.find_value(rows, "—", &if(&1.id == id, do: &1.name))
  defp kinds, do: [{"Смена", "shift"}, {"Перерыв", "break"}, {"Закрытое время", "closed"}]
  defp weekdays, do: Enum.with_index(@weekdays, 1)
  defp date_label(%{day: %Date{} = day}), do: Calendar.strftime(day, "%d.%m.%Y")
  defp date_label(%{weekday: day}), do: Enum.at(@weekdays, day - 1)

  defp kind_label(kind),
    do: Enum.find_value(kinds(), &if(elem(&1, 1) == to_string(kind), do: elem(&1, 0)))

  defp hour(%Time{} = time), do: Calendar.strftime(time, "%H:%M")
  defp hour(nil), do: nil
  defp hour(value), do: value

  defp relevant?(rule, day), do: rule.day == day or rule.weekday == Date.day_of_week(day)

  defp money(minor),
    do: "#{div(minor, 100)},#{String.pad_leading(to_string(rem(minor, 100)), 2, "0")}"

  defp permission_fields(%{role: :admin}, org) do
    if :payments in org.enabled_blocks,
      do: @permissions,
      else: Enum.reject(@permissions, &(elem(&1, 0) == "refund_payments"))
  end

  defp permission_fields(_, _), do: Enum.take(@permissions, 1)

  defp role_label(role), do: WorkplaceLayout.role_label(role)

  defp selected(values, key, fallback), do: Map.get(values, key, fallback)

  defp selected_branches(values, fallback),
    do: Enum.map(selected(values, "branch_ids", fallback), &to_string/1)

  defp amounts(preview) do
    for {status, currencies} <- preview.summary["amounts"] || %{},
        {currency, amount} <- currencies,
        do: {status, currency, amount}
  end

  defp payment_label("succeeded"), do: "Оплата подтверждена"
  defp payment_label("pending"), do: "Оплата ожидается"
  defp payment_label("review"), do: "Оплата сверяется"
  defp payment_label("canceled"), do: "Оплата отменена"
  defp payment_label(_), do: "Оплата"

  defp refund_text(payment) do
    " · #{refund_label(payment["refund"])} #{money(payment["refund_minor"])} #{payment["currency"]}"
  end

  defp refund_label("succeeded"), do: "Возвращено"
  defp refund_label("failed"), do: "Ошибка возврата"
  defp refund_label("canceled"), do: "Возврат отменён"
  defp refund_label(_), do: "Возврат в обработке"

  defp slot_time(slot, branch) do
    slot.starts_at |> DateTime.shift_zone!(branch.time_zone) |> Calendar.strftime("%H:%M")
  end

  defp branch_fields, do: @branch_fields
  defp rule_fields, do: @rule_fields
  defp service_fields, do: @service_fields

  defp availability_options(offerings, performer, services) do
    eligible = for o <- offerings, o.performer_id == performer.id, do: o.service_id
    services |> Enum.filter(&(&1.id in eligible)) |> options()
  end

  defp price_fields(assigns) do
    ~H"""
    <.field name="price" label="Цена" inputmode="decimal" value={selected(@values, "price", @offering && money(@offering.price_minor))} error={@errors["price"] || @errors["price_minor"]} />
    <.field name="currency" label="Валюта" value={selected(@values, "currency", if(@offering, do: @offering.currency, else: "RUB"))} error={@errors["currency"]} />
    <label :if={@online}>
      <input type="checkbox" name="public" value="true" checked={if map_size(@values) > 0, do: @values["public"] == "true", else: @offering && @offering.public} />
      Доступна онлайн
    </label>
    """
  end

  defp schedule_fields(assigns) do
    ~H"""
    <.field name="kind" label="Правило" type="select" options={kinds()} value={val(@values, @rule, "kind") || :shift} error={@errors["kind"]} />
    <.field name="day" label="Дата" type="date" value={selected(@values, "day", if(@rule, do: @rule.day, else: @day))} error={@errors["day"]} />
    <.field name="weekday" label="Или повторять по дням недели" type="select" options={[{"Без повтора", ""} | weekdays()]} value={val(@values, @rule, "weekday")} error={@errors["weekday"]} />
    <div :if={to_string(val(@values, @rule, "kind")) != "closed"} class="admin-filters">
      <.field name="starts_at" label="Начало" type="time" value={hour(val(@values, @rule, "starts_at"))} error={@errors["starts_at"]} />
      <.field name="ends_at" label="Окончание" type="time" value={hour(val(@values, @rule, "ends_at"))} error={@errors["ends_at"]} />
    </div>
    """
  end
end
