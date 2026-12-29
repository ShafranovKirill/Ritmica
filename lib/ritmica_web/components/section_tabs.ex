defmodule RitmicaWeb.SectionTabs do
  @moduledoc """
  Panels stay mounted so switching sections preserves form values.
  Use a stable, page-unique id per panel. Stacked forms use scroll links instead.
  """
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  attr(:id, :string, required: true)
  attr(:label, :string, required: true)
  attr(:stacked, :boolean, default: false)
  attr(:extra_links, :list, default: [])

  slot :panel, required: true do
    attr(:id, :string, required: true)
    attr(:label, :string, required: true)
    attr(:tab_id, :string)
    attr(:error, :boolean)
  end

  slot(:inner_block)

  def sections(%{stacked: true} = assigns) do
    ~H"""
    <RitmicaWeb.AdminFields.section_nav sections={Enum.map(@panel, &{&1.id, &1.label, &1[:error]}) ++ @extra_links} />
    <div class="admin-stack">
      <div :for={panel <- @panel} id={panel.id} role="region" aria-label={panel.label} tabindex="-1" class="admin-stack">
        {render_slot(panel)}
      </div>
      {render_slot(@inner_block)}
    </div>
    """
  end

  def sections(assigns) do
    ~H"""
    <div id={@id} class="section-tabs" phx-hook="SectionTabs">
      <svg class="section-tabs-outline" aria-hidden="true" focusable="false">
        <path />
      </svg>
      <div class="section-tabs-rail">
        <div class="section-tabs-list" role="tablist" aria-label={@label} aria-orientation="vertical">
          <SaladUI.Button.button :for={{panel, index} <- Enum.with_index(@panel)}
            type="button" variant="outline" class="work-button work-outline" role="tab"
            id={panel[:tab_id] || panel.id <> "-tab"} aria-controls={panel.id}
            aria-selected={to_string(index == 0)} tabindex={if index == 0, do: "0", else: "-1"}>
            <span>{panel.label}<small :if={panel[:error]}>{gettext("Проверьте поля")}</small></span>
          </SaladUI.Button.button>
        </div>
      </div>
      <div class="section-tabs-content">
        <div :for={{panel, index} <- Enum.with_index(@panel)} id={panel.id} role="tabpanel"
          aria-labelledby={panel[:tab_id] || panel.id <> "-tab"} tabindex="0" hidden={index != 0} class="admin-stack">
          {render_slot(panel)}
        </div>
      </div>
    </div>
    """
  end
end
