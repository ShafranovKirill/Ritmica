defmodule Ritmica.OrganizationTransfer do
  @moduledoc """
  Migration-role operations for one legacy studio. The run ID binds each
  checkpoint to its route generation, approved host, code and restored backup.
  """

  alias Ritmica.{
    OrganizationCatalog,
    OrganizationMigrator,
    OrganizationSchema,
    OrganizationStorage,
    OrganizationTransferData,
    Repo,
    SiteAddresses
  }

  alias Ritmica.Organizations.Organization

  def begin(organization_id, subdomain, revision, backup_reference)
      when is_binary(revision) and byte_size(revision) in 1..128 and
             is_binary(backup_reference) and byte_size(backup_reference) in 1..255 do
    with {:ok, host} <- SiteAddresses.subdomain_host(subdomain) do
      transition(organization_id, fn ->
        with {:ok, %{source: "legacy", state: "active", schema_version: nil} = route} <-
               OrganizationStorage.lock_route(organization_id, :transition),
             :ok <- require_unused_prefix(organization_id),
             :ok <- SiteAddresses.check_transfer_host(organization_id, host) do
          id = Ecto.UUID.generate()

          Repo.query!(
            """
            INSERT INTO platform.organization_transfers
              (id, organization_id, generation, schema_version, revision, backup_reference, host, phase)
            VALUES ($1::text::uuid, $2, $3, $4, $5, $6, $7, 'paused')
            """,
            [
              id,
              organization_id,
              route.generation,
              OrganizationMigrator.target(),
              revision,
              backup_reference,
              host
            ]
          )

          # The foreign keys to shared tables are installed in this short
          # transaction. The subsequent copy takes no DDL locks on shared tables.
          {:ok, _} = OrganizationMigrator.prepare_transfer(organization_id)

          Repo.query!(
            "UPDATE platform.organization_routes SET state = 'paused' WHERE organization_id = $1",
            [organization_id]
          )

          {:ok, id}
        else
          {:ok, _} -> {:error, :route_not_transferable}
          error -> error
        end
      end)
    end
  end

  def copy(organization_id, id, revision) do
    result =
      transition(
        organization_id,
        fn ->
          with {:ok, run} <- checkpoint(organization_id, id, revision) do
            case run do
              %{phase: "verified", report: report} ->
                {:ok, report}

              %{phase: "paused"} ->
                copy_rows(organization_id, id, run)

              _ ->
                {:error, :invalid_checkpoint}
            end
          end
        end,
        snapshot: true
      )

    case result do
      {:ok, _} ->
        result

      {:error, reason}
      when reason in [:transfer_already_running, :unknown_transfer, :invalid_checkpoint] ->
        result

      {:error, reason} ->
        code = if is_tuple(reason), do: elem(reason, 0), else: reason
        record_copy_error(organization_id, id, revision, to_string(code))
        result
    end
  end

  def switch(organization_id, id, revision) do
    transition(organization_id, fn ->
      with {:ok, run} <- checkpoint(organization_id, id, revision),
           {:ok, route} <- OrganizationStorage.lock_route(organization_id, :transition) do
        case {run.phase, route} do
          {"switched", %{source: "studio", generation: generation}}
          when generation == run.generation + 1 ->
            {:ok, :switched}

          {"verified", %{source: "legacy", state: "paused", generation: generation}}
          when generation == run.generation ->
            switch_route(organization_id, id, run)

          _ ->
            {:error, :invalid_checkpoint}
        end
      end
    end)
  end

  def cancel(organization_id, id, revision) do
    transition(organization_id, fn ->
      with {:ok, run} <- checkpoint(organization_id, id, revision),
           {:ok, route} <- OrganizationStorage.lock_route(organization_id, :transition),
           :ok <- paused_legacy(route, run) do
        Repo.query!(
          "UPDATE platform.organization_routes SET state = 'active' WHERE organization_id = $1",
          [organization_id]
        )

        Repo.query!(
          """
          UPDATE platform.organization_transfers SET phase = 'cancelled', opened_at = clock_timestamp()
          WHERE id = $1::text::uuid
          """,
          [id]
        )

        {:ok, :cancelled}
      end
    end)
  end

  @doc "Disables studio commands after an incident without changing their source."
  def pause_after_switch(organization_id, id, revision) do
    transition(organization_id, fn ->
      with {:ok, %{phase: "switched", generation: generation}} <-
             checkpoint(organization_id, id, revision),
           {:ok, %{source: "studio", generation: current}} when current == generation + 1 <-
             OrganizationStorage.lock_route(organization_id, :transition) do
        Repo.query!(
          "UPDATE platform.organization_routes SET state = 'paused' WHERE organization_id = $1",
          [organization_id]
        )

        Repo.query!(
          """
          UPDATE platform.organization_transfers
          SET report = jsonb_set(report, '{recovery}', coalesce(report->'recovery','[]')
              || jsonb_build_array(jsonb_build_object('paused_at', clock_timestamp())))
          WHERE id = $1::text::uuid
          """,
          [id]
        )

        {:ok, :paused}
      else
        {:ok, _} -> {:error, :invalid_checkpoint}
        error -> error
      end
    end)
  end

  @doc "Reopens the current studio after an operator reconciles post-switch changes."
  def resume_after_reconciliation(organization_id, id, revision, evidence)
      when is_binary(evidence) and byte_size(evidence) in 1..255 do
    transition(organization_id, fn ->
      with {:ok, %{phase: "switched", generation: generation}} <-
             checkpoint(organization_id, id, revision),
           {:ok,
            %{source: "studio", state: "paused", generation: current, schema_version: version}}
           when current == generation + 1 <-
             OrganizationStorage.lock_route(organization_id, :transition),
           true <- OrganizationMigrator.supported?(version),
           ^version <- List.last(OrganizationMigrator.history(organization_id)),
           {:ok, _} <- OrganizationTransferData.verify_current(organization_id) do
        Repo.query!(
          """
          UPDATE platform.organization_transfers
          SET report = jsonb_set(report, '{recovery}', coalesce(report->'recovery','[]')
              || jsonb_build_array(jsonb_build_object('reopened_at', clock_timestamp(), 'evidence', $2::text)))
          WHERE id = $1::text::uuid
          """,
          [id, evidence]
        )

        Repo.query!(
          "UPDATE platform.organization_routes SET state = 'active' WHERE organization_id = $1",
          [organization_id]
        )

        {:ok, :resumed}
      else
        {:error, _} = error -> error
        _ -> {:error, :invalid_checkpoint}
      end
    end)
  end

  defp record_copy_error(org, id, revision, error_code) do
    Repo.query!(
      """
      UPDATE platform.organization_transfers
      SET report = jsonb_set(coalesce(report, '{}'), '{last_error}',
          jsonb_build_object('code', $4::text, 'at', clock_timestamp()))
      WHERE organization_id = $1 AND id = $2::text::uuid AND revision = $3 AND phase = 'paused'
      """,
      [org, id, revision, error_code]
    )
  end

  defp copy_rows(organization_id, id, run) do
    with {:ok, route} <- read_route(organization_id),
         :ok <- paused_legacy(route, run),
         {:ok, :verified} <- OrganizationCatalog.verify(),
         version when version == run.schema_version <-
           List.last(OrganizationMigrator.history(organization_id)),
         {:ok, report} <- OrganizationTransferData.copy_and_verify(organization_id) do
      report = Map.put(report, :queue_at_verification, queue_status(organization_id))

      Repo.query!(
        """
        UPDATE platform.organization_transfers
        SET phase = 'verified', verified_at = clock_timestamp(), report = $2
        WHERE id = $1::text::uuid
        """,
        [id, report]
      )

      {:ok, report}
    else
      value when is_integer(value) or is_nil(value) -> {:error, :unexpected_studio_version}
      error -> error
    end
  end

  defp switch_route(organization_id, id, run) do
    organization = Repo.get!(Organization, organization_id, prefix: "public")
    context = %OrganizationStorage{organization_id: organization_id, source: :legacy}

    with :ok <-
           Repo.with_organization(context, fn ->
             Ritmica.Publication.sync_transferred_branch_paths(organization)
           end),
         version when version == run.schema_version <-
           List.last(OrganizationMigrator.history(organization_id)) do
      OrganizationSchema.grant_application_access(
        organization_id,
        System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")
      )

      Repo.query!(
        """
        UPDATE platform.organization_routes
        SET source = 'studio', state = 'active', generation = generation + 1,
            schema_version = $2, primary_form_id = $3,
            migration_checked_at = clock_timestamp()
        WHERE organization_id = $1
        """,
        [organization_id, version, organization.primary_form_id]
      )

      with {:ok, _} <- SiteAddresses.bind_transfer_host(organization_id, run.host) do
        Repo.query!(
          """
          UPDATE platform.organization_transfers
          SET phase = 'switched', opened_at = clock_timestamp()
          WHERE id = $1::text::uuid
          """,
          [id]
        )

        {:ok, :switched}
      end
    else
      value when is_integer(value) or is_nil(value) -> {:error, :unexpected_studio_version}
      error -> error
    end
  end

  defp transition(organization_id, fun, opts \\ []) do
    OrganizationStorage.studio_prefix(organization_id)

    Repo.transact(
      fn ->
        if Keyword.get(opts, :snapshot),
          do: Repo.query!("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")

        OrganizationMigrator.lock_timeout()

        case Repo.query!("SELECT pg_try_advisory_xact_lock($1)", [-organization_id]).rows do
          [[true]] -> fun.()
          [[false]] -> {:error, :transfer_already_running}
        end
      end,
      timeout: 120_000
    )
  rescue
    error in Postgrex.Error ->
      {:error, {:database, error.postgres.code, error.postgres[:constraint]}}
  end

  defp checkpoint(organization_id, id, revision) do
    with {:ok, id} <- Ecto.UUID.cast(id) do
      case Repo.query!(
             """
             SELECT generation, schema_version, host, phase, report
             FROM platform.organization_transfers
             WHERE organization_id = $1 AND id = $2::text::uuid AND revision = $3
             """,
             [organization_id, id, revision]
           ).rows do
        [[generation, version, host, phase, report]] ->
          {:ok,
           %{
             generation: generation,
             schema_version: version,
             host: host,
             phase: phase,
             report: report
           }}

        [] ->
          {:error, :unknown_transfer}
      end
    else
      :error -> {:error, :unknown_transfer}
    end
  end

  defp paused_legacy(%{source: "legacy", state: "paused", generation: generation}, run)
       when generation == run.generation and run.phase in ["paused", "verified"], do: :ok

  defp paused_legacy(_, _), do: {:error, :invalid_checkpoint}

  defp read_route(organization_id) do
    case Repo.query!(
           "SELECT source, state, generation FROM platform.organization_routes WHERE organization_id = $1",
           [organization_id]
         ).rows do
      [[source, state, generation]] ->
        {:ok, %{source: source, state: state, generation: generation}}

      [] ->
        {:error, :not_found}
    end
  end

  defp require_unused_prefix(organization_id) do
    prefix = OrganizationStorage.studio_prefix(organization_id)

    case Repo.query!("SELECT to_regnamespace($1) IS NULL", [prefix]).rows do
      [[true]] -> :ok
      _ -> {:error, :target_schema_already_exists}
    end
  end

  defp queue_status(organization_id) do
    Repo.query!(
      """
      SELECT queue, state::text, count(*)::bigint,
             greatest(0, extract(epoch FROM clock_timestamp() - min(scheduled_at)))::bigint
      FROM public.oban_jobs
      WHERE state IN ('available', 'scheduled', 'executing', 'retryable')
        AND args->>'organization_id' = $1
      GROUP BY queue, state ORDER BY queue, state
      """,
      [Integer.to_string(organization_id)]
    ).rows
  end
end
