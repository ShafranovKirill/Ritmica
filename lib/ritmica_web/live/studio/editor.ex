defmodule RitmicaWeb.StudioLive.Editor do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  alias Ritmica.{Organizations}
  alias RitmicaWeb.{AdminFields, StudioNavigation}

  attr(:id, :string, required: true)
  attr(:context, :map, required: true)
  attr(:save, :any, required: true)
  attr(:validate, :any, default: nil)
  attr(:revision, :string, default: nil)
  attr(:review, :any, default: nil)
  slot(:review_details)
  attr(:button, :string, default: nil)
  attr(:manual_save, :boolean, default: true)
  attr(:autosave_fields, :list, default: [])
  attr(:track_changes, :boolean, default: true)
  attr(:danger, :boolean, default: false)
  attr(:undo_kind, :any, default: nil)
  attr(:undo_id, :integer, default: nil)
  attr(:undo_if, :any, default: nil)
  slot(:inner_block, required: true)

  def editor(assigns) do
    ~H"""
    <.live_component
      module={__MODULE__}
      id={@context.scope <> ":" <> @id}
      form_id={@id}
      context={@context}
      save={@save}
      validate={@validate}
      revision={@revision}
      review={@review}
      review_details={@review_details}
      button={@button || gettext("Сохранить")}
      manual_save={@manual_save}
      autosave_fields={@autosave_fields}
      track_changes={@track_changes}
      danger={@danger}
      undo_kind={@undo_kind}
      undo_id={@undo_id}
      undo_if={@undo_if}
      fields={@inner_block}
    />
    """
  end

  @impl true
  def mount(socket), do: {:ok, clear(socket)}

  # Once the parent has refreshed, render the persisted field from the record.
  # Other tabs can still have drafts, so clearing the entire editor would lose work.
  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)

    saved = socket.assigns[:saved_fields] || []

    values =
      Enum.reduce(saved, socket.assigns.values, fn {keys, value}, values ->
        if get_in(values, keys) == value, do: elem(pop_in(values, keys), 1), else: values
      end)

    {:ok, assign(socket, values: values, saved_fields: [])}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <form
      id={@form_id}
      phx-target={@myself}
      phx-change={if @track_changes, do: "validate"}
      phx-submit="save"
      data-admin-editor={@track_changes} data-editor-key={@id}
      class="admin-stack"
      novalidate
    >
      <input :if={@revision} type="hidden" name="revision" value={Map.get(@values, "revision", @revision)} />
      {render_slot(@fields, {@values, @errors})}
      <div :if={@reviewed} role="status" class="admin-stack">
        <input type="hidden" name="confirmation" value={@reviewed.token} />
        <%= if Map.has_key?(@reviewed,:shared) do %>
          <p>{if @reviewed.shared, do: gettext("Позиция станет общей для текущих и новых локаций. Других локаций сейчас — %{count}.",count: @reviewed.count), else: gettext("Позиция останется только здесь. Других локаций, которые потеряют доступ, — %{count}.",count: @reviewed.count)}</p>
        <% else %>
          {render_slot(@review_details, @reviewed.rows)}
        <% end %>
      </div>
      <RitmicaWeb.WorkplaceControls.toast :if={@notice} id={@form_id <> "-notice"}>
        {@notice}
      </RitmicaWeb.WorkplaceControls.toast>
      <AdminFields.save_bar :if={@manual_save} danger={@danger} label={cond do
    !@reviewed -> @button
    Map.has_key?(@reviewed,:shared) -> gettext("Подтвердить изменение")
    true -> gettext("Подтвердить назначения")
    end} />
    </form>
    """
  end

  @impl true
  def handle_event("validate", params, socket) do
    errors =
      if validate = socket.assigns.validate,
        do: AdminFields.errors({:error, validate.(params)}),
        else: %{}

    {:noreply,
     assign(socket,
       values: Map.delete(params, "password"),
       errors: errors,
       notice: nil,
       reviewed: nil
     )}
  end

  def handle_event("autosave", %{"name" => name, "value" => value}, socket)
      when is_binary(name) and is_binary(value) do
    %{context: context, autosave_fields: fields} = socket.assigns

    with true <- name in fields,
         {:ok, org} <- authorized_org(context),
         params = Plug.Conn.Query.decode(URI.encode_query(%{name => value})),
         {:ok, %{token: token}} <- submit_with_undo(socket, params, org) do
      send(self(), {:studio_saved, context.scope, token})
      keys = String.split(name, ["[", "]"], trim: true)
      {:reply, %{ok: true}, update(socket, :saved_fields, &[{keys, value} | &1])}
    else
      {:error, :unauthenticated} ->
        {:noreply, RitmicaWeb.WorkplaceAuth.expired(socket)}

      {:error, reason} ->
        errors = AdminFields.errors({:error, reason})
        {:reply, %{ok: false}, assign(socket, errors: Map.merge(socket.assigns.errors, errors))}

      _ ->
        {:reply, %{ok: false}, socket}
    end
  end

  def handle_event("save", params, socket) do
    %{context: context, form_id: form_id} = socket.assigns

    with {:ok, org} <- authorized_org(context),
         false <- Map.has_key?(params, "organization_id") or Map.has_key?(params, "branch_id") do
      case submit_with_undo(socket, params, org) do
        {:error, {:scope_review, reviewed}} ->
          {:noreply, assign(socket, reviewed: reviewed, values: params, errors: %{}, notice: nil)}

        {:review, reviewed} ->
          {:noreply, assign(socket, reviewed: reviewed, values: params, errors: %{}, notice: nil)}

        {:ok, %{token: token, value: saved}} ->
          if context[:setup_branch_creation] do
            send(self(), {:studio_setup_branch_saved, context.scope, saved.id, token})
          else
            send(self(), {:studio_saved, context.scope, token})
          end

          {:noreply,
           socket
           |> clear()
           |> push_event("editor:saved", %{id: form_id, reset: Map.has_key?(params, "password")})}

        {:ok, _} ->
          send(self(), {:studio_saved, context.scope, nil})

          {:noreply,
           socket
           |> clear()
           |> push_event("editor:saved", %{id: form_id, reset: Map.has_key?(params, "password")})}

        {:error, reason} ->
          invalid(socket, params, reason)
      end
    else
      {:error, :unauthenticated} -> {:noreply, RitmicaWeb.WorkplaceAuth.expired(socket)}
      {:error, reason} -> invalid(socket, params, reason)
      _ -> invalid(socket, params, :forbidden)
    end
  end

  defp authorized_org(context) do
    with {:ok, actor} <- RitmicaWeb.WorkplaceAuth.current(context.token, "staff", context.actor),
         {:ok, orgs} <- Organizations.list_for_account(actor),
         %{} = org <- Enum.find(orgs, &(&1.id == context.org)),
         true <- StudioNavigation.allowed_section?(org, context.section, context.action) do
      {:ok, org}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :forbidden}
    end
  end

  defp submit_with_undo(%{assigns: %{undo_kind: nil}} = socket, params, org),
    do: submit(socket, params, org)

  # Creating a category inline is a second mutation in the service transaction.
  defp submit_with_undo(
         %{assigns: %{undo_kind: :service}} = socket,
         %{"category_id" => "new"} = params,
         org
       ),
       do: submit(socket, params, org)

  defp submit_with_undo(%{assigns: %{undo_if: check}} = socket, params, org)
       when is_function(check, 1) do
    if check.(params), do: issue_receipt(socket, params, org), else: submit(socket, params, org)
  end

  defp submit_with_undo(socket, params, org), do: issue_receipt(socket, params, org)

  defp issue_receipt(%{assigns: assigns} = socket, params, org) do
    result =
      Ritmica.Undo.run(assigns.context.actor, org.id, assigns.undo_kind, assigns.undo_id, fn ->
        case submit(socket, params, org) do
          {:review, preview} -> {:error, {:undo_review, preview}}
          other -> other
        end
      end)

    case result do
      {:error, {:undo_review, preview}} -> {:review, preview}
      other -> other
    end
  end

  defp submit(%{assigns: %{review: review, reviewed: reviewed, save: save}}, params, org) do
    if review && (is_nil(reviewed) or params["confirmation"] != reviewed.token) do
      with {:ok, preview} <- review.(params, org), do: {:review, preview}
    else
      save.(params, org)
    end
  end

  defp clear(socket), do: assign(socket, values: %{}, errors: %{}, notice: nil, reviewed: nil)

  defp invalid(socket, params, reason) do
    errors = AdminFields.errors({:error, reason})
    notice = if map_size(errors) == 0, do: RitmicaWeb.StudioErrors.error_message(reason)

    {:noreply,
     socket
     |> assign(
       values: Map.delete(params, "password"),
       errors: errors,
       notice: notice,
       reviewed: nil
     )
     |> push_event("editor:invalid", %{id: socket.assigns.form_id})}
  end

  def value(values, row, key) do
    Map.get_lazy(values, key, fn ->
      if row, do: Map.get(row, String.to_existing_atom(key))
    end)
  end
end
