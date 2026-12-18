defmodule Ritmica.Publication.EditorScope do
  @moduledoc "Editor authorization, organization lock and active page lookup."
  alias Ritmica.{Access, Audit, OrganizationStorage, Organizations, Repo}
  alias Ritmica.Publication.Page

  def authorize_media(actor, org, form) do
    manage(actor, org, fn organization ->
      with :ok <- online(organization), {:ok, page} <- get_page(org, form), do: {:ok, page.id}
    end)
  end

  def find_page(org, nil), do: Repo.get_by(Page, organization_id: org, default_path: true)
  def find_page(org, id), do: Repo.get_by(Page, organization_id: org, id: id)

  def get_page(org, id) do
    case find_page(org, id) do
      %Page{archived_at: nil} = page -> {:ok, page}
      _ -> {:error, :not_found}
    end
  end

  def online(%{enabled_blocks: blocks}) do
    if :online_booking in blocks, do: :ok, else: {:error, :block_disabled}
  end

  def manage(actor, org, fun) do
    callback = fn context ->
      Repo.with_organization(context, fn ->
        with {:ok, organization} <- Organizations.lock(org) do
          source = if Access.operator(actor) == :ok, do: :operator, else: :staff
          Audit.with_source(source, actor, fn -> fun.(organization) end)
        end
      end)
    end

    if Access.operator(actor) == :ok do
      OrganizationStorage.for_organization(org, callback)
    else
      Ritmica.Access.for_account(actor, org, :manage, fn context, _ -> callback.(context) end)
    end
  end
end
