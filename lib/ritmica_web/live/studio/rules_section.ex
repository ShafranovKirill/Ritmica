defmodule RitmicaWeb.StudioLive.RulesSection do
  @moduledoc false
  use Phoenix.Component

  import RitmicaWeb.StudioLive.Editor, only: [editor: 1, value: 3]

  import RitmicaWeb.AdminFields, only: [field: 1]
  alias Ritmica.{Organizations, Payments}
  alias Ritmica.Organizations.Branch

  embed_templates("rules_section.html")

  attr(:data, :map, required: true)
  attr(:context, :map, required: true)
  def section(assigns), do: rules_section(assigns)

  @rule_fields [
    {"booking_step_minutes", "Шаг начала, мин", "number"},
    {"booking_horizon_days", "Горизонт записи, дней", "number"},
    {"booking_notice_minutes", "Минимум до начала, мин", "number"},
    {"cancellation_notice_minutes", "Минимум до самостоятельной отмены, мин", "number"}
  ]
  def load(actor, org) do
    case Payments.cancellation_policies(actor, org) do
      {:ok, policies} -> {:ok, %{payment_policies: policies}}
      {:error, :block_disabled} -> {:ok, %{payment_policies: []}}
      error -> error
    end
  end

  defp rule_fields, do: @rule_fields

  defp save_booking_rules(actor, org, branch, params),
    do:
      Organizations.update_branch(
        actor,
        org,
        branch,
        Map.take(params, Enum.map(@rule_fields, &elem(&1, 0)))
      )
end
