defmodule RitmicaWeb.BookingTranslation do
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext
  alias Phoenix.LiveView.JS

  attr(:context, :map, required: true)
  attr(:field, :string, required: true)
  attr(:label, :string, required: true)
  attr(:record, :any, default: nil)
  attr(:values, :map, required: true)
  attr(:errors, :map, required: true)
  attr(:prefix, :string, required: true)
  attr(:group, :string, default: "translations")
  attr(:rich, :boolean, default: false)
  attr(:max, :integer, default: 160)

  def field(assigns) do
    %{record: item, field: key, group: group} = assigns
    old = item && get_in(Map.get(item, :translations), ["en", key])
    legacy = if item && key == "public_name", do: item.public_name_en
    value = get_in(assigns.values, [group, "en", key]) || old || legacy

    assigns =
      assign(assigns,
        id: "#{assigns.prefix}-en-#{key}",
        value: value,
        name: "#{group}[en][#{key}]",
        error: assigns.errors[group]
      )

    ~H"""
    <div :if={@context[:booking_english]} class="admin-stack">
      <SaladUI.Button.button type="button" class="work-button work-outline" variant="outline"
        aria-label={gettext("Перевод на английский · %{field}",field: @label)} aria-controls={@id} aria-expanded={to_string(!!@error)}
        phx-click={JS.toggle_attribute({"aria-expanded","true","false"}) |> JS.toggle_attribute({"hidden","hidden"},to: "##{@id}")}>
        <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" aria-hidden="true">
          <path d="M2 5h13M8 2v3m4 0Q10 14 2 17M5 8q2 5 6 7m1 7 5-13 5 13m-8-5h6"/>
        </svg>
        EN
      </SaladUI.Button.button>
      <div id={@id} hidden={!@error}>
        <RitmicaWeb.RichDescription.editor :if={@rich} id={@id <> "-editor"} name={@name}
          label={@label <> " · EN"} value={@value} error={@error} />
        <RitmicaWeb.AdminFields.field :if={!@rich} name={@name} label={@label <> " · EN"}
          type={if @max > 255, do: "textarea", else: "text"} value={@value} maxlength={@max} error={@error} />
      </div>
    </div>
    """
  end
end
