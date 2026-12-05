defmodule Ritmica.Publication.Funnel do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.{Access, Repo}
  alias Ritmica.Publication.{Page, PublishedForm}
  alias Ritmica.Scheduling.{Booking, Event}

  @salt "public-booking-funnel-v1"
  @max_age 3_600
  @steps ~w(opened booking_kind branch service performer time details contacts submitted login payment repeat)
  @sources ~w(site widget maps social email ads)

  defmodule Entry do
    use Ecto.Schema

    @primary_key false
    schema "booking_funnel_events" do
      field(:form_id, :id)
      field(:version_id, :id)
      field(:journey, Ecto.UUID)
      field(:step, :string)
      field(:source, :string)
      field(:link_key, :string)
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end
  end

  def issue(form, link_key, params) do
    if policy = consent_version(form.content) do
      link_key = link_key || ""
      source = params["source"]

      source =
        cond do
          source in @sources -> source
          params["embed"] in ~w(inline modal groups) -> "widget"
          true -> "direct"
        end

      Phoenix.Token.sign(
        RitmicaWeb.Endpoint,
        @salt,
        {form.form_id, form.version, policy, Ecto.UUID.generate(), source, link_key}
      )
    end
  end

  def ingest(ref, %{"token" => token, "consent" => true, "steps" => steps})
      when is_list(steps) do
    PublishedForm.with_version(ref, fn _, page, version ->
      with {:ok, {journey, source, link_key}} <- verify(token, page, version),
           true <- length(steps) <= length(@steps) and Enum.all?(steps, &(&1 in @steps)) do
        now = DateTime.utc_now()

        rows =
          for step <- Enum.uniq(steps) do
            %{
              form_id: page.id,
              version_id: version.id,
              journey: journey,
              step: step,
              source: source,
              link_key: link_key,
              inserted_at: now
            }
          end

        Repo.insert_all(Entry, rows, on_conflict: :nothing, log: false)
        {:ok, :accepted}
      else
        _ -> {:error, :invalid_input}
      end
    end)
  end

  def ingest(_, _), do: {:error, :invalid_input}

  def booking_journey(%{"funnel" => token, "consents" => %{"analytics" => true}}, page, version) do
    case verify(token, page, version) do
      {:ok, {journey, _, _}} ->
        journey

      _ ->
        nil
    end
  end

  def booking_journey(_, _, _), do: nil

  def report(actor, org, form_id) do
    Access.run_in_block(actor, org, :manage, :online_booking, fn _ ->
      with {:ok, _} <- Access.found(Repo.get_by(Page, id: form_id, organization_id: org)) do
        since = DateTime.add(DateTime.utc_now(), -30, :day)
        visits = from(e in Entry, where: e.form_id == ^form_id and e.inserted_at >= ^since)

        steps =
          Repo.all(
            from(e in visits,
              group_by: [e.version_id, e.source, e.link_key, e.step],
              select: %{
                version: e.version_id,
                source: e.source,
                link: e.link_key,
                step: e.step,
                count: count(e.journey)
              }
            )
          )

        results =
          Repo.all(
            from(e in visits,
              join: b in Booking,
              on:
                b.organization_id == ^org and
                  fragment("?->>'booking_journey' = ?::uuid::text", b.terms, e.journey),
              join: event in Event,
              on: event.organization_id == b.organization_id and event.booking_id == b.id,
              where:
                e.step == "opened" and event.kind in [:confirmed, :rescheduled, :cancelled] and
                  (event.kind != :confirmed or is_nil(b.rescheduled_from_id)) and
                  event.inserted_at >= ^since,
              group_by: [e.version_id, e.source, e.link_key, event.kind, is_nil(b.session_id)],
              select: %{
                version: e.version_id,
                source: e.source,
                link: e.link_key,
                kind: event.kind,
                individual: is_nil(b.session_id),
                count: count(b.id, :distinct)
              }
            )
          )

        {:ok, steps ++ Enum.map(results, &Map.put(&1, :step, result_step(&1)))}
      end
    end)
  end

  defp result_step(%{kind: :confirmed, individual: true}), do: "individual_confirmed"
  defp result_step(%{kind: :confirmed}), do: "group_confirmed"
  defp result_step(%{kind: kind}), do: Atom.to_string(kind)

  defp verify(token, page, version) when is_binary(token) and byte_size(token) <= 1024 do
    with policy when is_binary(policy) <- consent_version(version.content),
         {:ok, {form_id, version_id, ^policy, journey, source, link_key}} <-
           Phoenix.Token.verify(RitmicaWeb.Endpoint, @salt, token, max_age: @max_age),
         true <-
           form_id == page.id and version_id == version.id and
             (version.content["target_key"] || "") == link_key do
      {:ok, {journey, source, link_key}}
    else
      _ -> {:error, :invalid_input}
    end
  end

  defp verify(_, _, _), do: {:error, :invalid_input}

  defp consent_version(%{"analytics_enabled" => true, "consents" => definitions}) do
    Enum.find_value(definitions, fn
      %{"purpose" => "analytics", "required" => false, "version" => version} -> version
      _ -> nil
    end)
  end

  defp consent_version(_), do: nil
end
