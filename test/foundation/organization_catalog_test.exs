defmodule Ritmica.OrganizationCatalogTest do
  use Ritmica.DataCase, async: false

  alias Ritmica.OrganizationCatalog

  test "catalog gate recognizes the migrated database and fails closed on unknown objects" do
    assert {:ok, :verified} = OrganizationCatalog.verify()
    Repo.query!("CREATE TABLE public.unknown_organization_object (id bigint)")

    assert {:error, {:catalog_mismatch, %{unknown: unknown}}} =
             Repo.transaction(
               fn ->
                 {:error, error} = OrganizationCatalog.verify()
                 Repo.rollback(error)
               end,
               mode: :savepoint
             )

    assert [["relation", "public.unknown_organization_object", _, _]] = unknown
  end

  test "catalog gate stops on an audit row with no demonstrated owner" do
    Repo.query!(
      "INSERT INTO public.audit_events (action, inserted_at) VALUES ('unknown.event', now())"
    )

    assert {:error, {:unassigned_rows, [{"audit_events", 1}]}} =
             Repo.transaction(
               fn ->
                 {:error, error} = OrganizationCatalog.verify()
                 Repo.rollback(error)
               end,
               mode: :savepoint
             )
  end
end
