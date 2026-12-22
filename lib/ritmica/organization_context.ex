defmodule Ritmica.OrganizationStorage.Context do
  @moduledoc false
  @type t :: %__MODULE__{
          organization_id: pos_integer(),
          source: :legacy | :studio,
          schema_version: pos_integer() | nil,
          primary_form_id: pos_integer() | nil
        }
  @enforce_keys [:organization_id, :source]
  defstruct [:organization_id, :source, :primary_form_id, :schema_version]

  @doc "Returns the explicitly selected Ecto query/insert prefix."
  def prefix(%__MODULE__{source: :legacy}), do: "public"

  def prefix(%__MODULE__{source: :studio, organization_id: organization_id}),
    do: studio_prefix(organization_id)

  def studio_prefix(organization_id)
      when is_integer(organization_id) and organization_id in 1..9_223_372_036_854_775_807,
      do: "org_#{organization_id}"

  def studio_prefix(_), do: raise(ArgumentError, "expected a positive organization ID")
end
