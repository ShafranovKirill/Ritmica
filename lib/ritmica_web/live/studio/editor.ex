defmodule RitmicaWeb.StudioLive.Editor do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  alias Ritmica.{Organizations, Workplace}
  alias RitmicaWeb.{AdminFields, StudioLive}

  attr(:id, :string, required: true)
  attr(:context, :map, required: true)
  attr(:save, :any, required: true)
  attr(:validate, :any, default: nil)
  attr(:button, :string, default: nil)
  attr(:track_changes, :boolean, default: true)
  attr(:danger, :boolean, default: false)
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
      button={@button || gettext("Сохранить")}
      track_changes={@track_changes}
      danger={@danger}
      fields={@inner_block}
    />
    """
  end

  @impl true
  def mount(socket), do: {:ok, clear(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <form
      id={@form_id}
      phx-target={@myself}
      phx-change={if @track_changes, do: "validate"}
      phx-submit="save"
      data-admin-editor={@track_changes}
      class="admin-stack"
      novalidate
    >
      {render_slot(@fields, {@values, @errors})}
      <p :if={@notice} class="admin-error" role="alert">{@notice}</p>
      <SaladUI.Button.button variant={if @danger, do: "destructive", else: "default"} class={["work-button", if(@danger, do: "work-danger", else: "work-primary")]} phx-disable-with={if @danger, do: gettext("Отзываем…"), else: gettext("Сохраняем…")}>
        {@button}
      </SaladUI.Button.button>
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
     assign(socket, values: Map.delete(params, "password"), errors: errors, notice: nil)}
  end

  def handle_event("save", params, socket) do
    %{context: context, save: save, form_id: form_id} = socket.assigns

    with {:ok, %{account_id: actor}} when actor == context.actor <-
           Workplace.authenticate(context.token, "staff"),
         {:ok, orgs} <- Organizations.list_for_account(actor),
         %{} = org <- Enum.find(orgs, &(&1.id == context.org)),
         true <- List.keymember?(StudioLive.sections(org), context.section, 0),
         {:ok, _} <- save.(params, org) do
      send(self(), {:studio_saved, context.scope})

      {:noreply,
       socket
       |> clear()
       |> push_event("admin:saved", %{id: form_id, reset: Map.has_key?(params, "password")})}
    else
      {:error, :unauthenticated} -> {:noreply, redirect(socket, to: "/admin/sign-in")}
      {:error, reason} -> invalid(socket, params, reason)
      _ -> invalid(socket, params, :forbidden)
    end
  end

  defp clear(socket), do: assign(socket, values: %{}, errors: %{}, notice: nil)

  defp invalid(socket, params, reason) do
    errors = AdminFields.errors({:error, reason})
    notice = if map_size(errors) == 0, do: StudioLive.error_message(reason)

    {:noreply,
     socket
     |> assign(values: Map.delete(params, "password"), errors: errors, notice: notice)
     |> push_event("admin:invalid", %{id: socket.assigns.form_id})}
  end

  def value(values, row, key) do
    Map.get_lazy(values, key, fn ->
      if row, do: Map.get(row, String.to_existing_atom(key))
    end)
  end
end
