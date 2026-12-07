defmodule RitmicaWeb.Disclosure do
  use Phoenix.Component

  alias SaladUI.Accordion

  attr(:class, :any, default: nil)
  attr(:trigger_class, :string, default: nil)
  attr(:open, :boolean, default: false)
  attr(:rest, :global)
  slot(:title, required: true)
  slot(:inner_block, required: true)

  def section(assigns) do
    ~H"""
    <div class={["work-disclosure", @class]} data-default-open={to_string(@open)} {@rest}>
      <Accordion.accordion>
        <Accordion.accordion_item class="work-disclosure-item">
          <Accordion.accordion_trigger open={@open} class={"work-disclosure-trigger #{@trigger_class}"}>
            {render_slot(@title)}
          </Accordion.accordion_trigger>
          <Accordion.accordion_content class="work-disclosure-content">
            {render_slot(@inner_block)}
          </Accordion.accordion_content>
        </Accordion.accordion_item>
      </Accordion.accordion>
    </div>
    """
  end
end
