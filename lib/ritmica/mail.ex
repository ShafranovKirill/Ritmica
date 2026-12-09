defmodule Ritmica.Mail.SystemDelivery do
  @moduledoc false
  use Ecto.Schema

  schema "notification_deliveries" do
    field(:rule_id, :id)
    field(:system_purpose, :string)
    field(:system_key, :string)
    field(:status, :string)
    field(:provider_id, :string)
    field(:due_at, :utc_datetime_usec)
    field(:email_payload, :binary, redact: true)
    field(:email_expires_at, :utc_datetime_usec)
    field(:email_guard, :map, redact: true)
    field(:email_attempts, :integer, default: 0)
    field(:email_result, :string)
    field(:email_recipient, :string)
    field(:email_template_version, :string)
    field(:email_postbox_id, :string)
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Ritmica.Mail do
  @moduledoc "Encrypted system mail and transport for transactional email."
  import Ecto.Query

  alias Ritmica.{EmailChallenges, EmailIdentity, OrganizationJobs, Repo}
  alias Ritmica.Mail.{Crypto, Postbox, SystemDelivery}

  @max_attempts 4
  @claim_seconds 120

  def delivery_audit(operator, id) when is_integer(id) do
    Ritmica.Access.run_operator(operator, fn ->
      records =
        Repo.all(
          from(d in "email_delivery_transitions",
            where: d.delivery_id == ^id,
            order_by: d.id,
            select:
              map(d, [
                :status,
                :reason,
                :attempts,
                :smtp_reference,
                :postbox_reference,
                :occurred_at
              ])
          )
        )

      {:ok, records}
    end)
  end

  def deliver(id, address, subject, text, html) do
    adapter = Application.get_env(:ritmica, :mail_adapter, Postbox)
    adapter.deliver(%{id: id, address: address, subject: subject, text: text, html: html})
  end

  def enqueue(purpose, operation_key, address, subject, text, html, opts \\ []) do
    with true <- Crypto.configured?(),
         {:ok, address, _} <- EmailChallenges.parse(address) do
      purpose = to_string(purpose)
      key = to_string(operation_key)
      context = context(purpose, key)
      now = DateTime.utc_now()
      expires_at = Keyword.get(opts, :expires_at, DateTime.add(now, 15, :minute))

      payload =
        Jason.encode!(%{address: address, subject: subject, text: text, html: html})

      Repo.transact(fn ->
        with {:ok, delivery} <-
               Repo.insert(
                 %SystemDelivery{
                   system_purpose: purpose,
                   system_key: key,
                   status: "pending",
                   due_at: now,
                   email_payload: Crypto.seal(context, payload),
                   email_expires_at: expires_at,
                   email_guard: Keyword.get(opts, :guard),
                   email_recipient: mask(address),
                   email_template_version: purpose <> "-ru-v1"
                 },
                 on_conflict: :nothing,
                 conflict_target:
                   {:unsafe_fragment,
                    "(system_purpose, system_key) WHERE system_purpose IS NOT NULL"}
               ),
             :ok <- enqueue_jobs(delivery.id, expires_at) do
          {:ok,
           if(delivery.id,
             do: delivery,
             else: Repo.get_by!(SystemDelivery, system_purpose: purpose, system_key: key)
           )}
        end
      end)
    else
      false -> {:error, :email_unavailable}
      error -> error
    end
  end

  defp enqueue_jobs(nil, _), do: :ok

  defp enqueue_jobs(id, expires_at) do
    args = OrganizationJobs.args(Repo.organization_id(), :delivery_id, id)

    with :ok <- bind_legacy_delivery(Repo.organization_id(), id),
         {:ok, _} <- Oban.insert(__MODULE__.Worker.new(args)),
         {:ok, _} <-
           Oban.insert(__MODULE__.Expiry.new(args, scheduled_at: expires_at)),
         do: :ok
  end

  @doc false
  def bind_legacy_delivery(nil, _), do: :ok

  def bind_legacy_delivery(org, id) do
    if is_nil(Repo.studio_id()) do
      Repo.insert_all("legacy_email_delivery_routes", [%{organization_id: org, delivery_id: id}],
        prefix: "platform",
        on_conflict: :nothing
      )
    end

    :ok
  end

  def cancel_challenges([]), do: :ok

  def cancel_challenges(ids) do
    active =
      from(d in SystemDelivery,
        where: d.system_purpose == "challenge" and d.system_key in ^ids
      )

    Repo.update_all(from(d in active, where: d.status == "pending"),
      set: [
        status: "skipped",
        email_result: "challenge_closed",
        email_payload: nil,
        updated_at: DateTime.utc_now()
      ]
    )

    Repo.update_all(from(d in active, where: d.status == "sending"),
      set: [email_payload: nil]
    )

    :ok
  end

  def process(id), do: process(legacy_organization(id), id)

  def process(org, id) do
    case OrganizationJobs.transaction(org, fn -> claim(id) end) do
      {:ok, {:send, delivery, envelope}} ->
        outcome =
          deliver(
            delivery_key(delivery, org),
            envelope["address"],
            envelope["subject"],
            envelope["text"],
            envelope["html"]
          )

        OrganizationJobs.transaction(org, fn -> {:ok, delivery_result(delivery, outcome)} end)
        |> OrganizationJobs.result()

      {:ok, other} ->
        other

      {:error, :organization_paused} ->
        {:snooze, 60}

      {:error, _} ->
        {:error, :email_processing_failed}
    end
  end

  defp claim(id) do
    delivery =
      Repo.one(
        from(d in SystemDelivery,
          where: d.id == ^id and not is_nil(d.system_purpose),
          lock: "FOR UPDATE"
        )
      )

    case delivery do
      %SystemDelivery{status: "pending"} = pending ->
        claim_pending(pending)

      %SystemDelivery{status: "sending", updated_at: updated} = sending ->
        if DateTime.diff(DateTime.utc_now(), updated, :second) < @claim_seconds do
          {:ok, {:snooze, @claim_seconds}}
        else
          transition(sending, "unknown", "send_interrupted", nil)
          {:ok, :ok}
        end

      _ ->
        {:ok, :ok}
    end
  end

  defp claim_pending(delivery) do
    with :gt <- DateTime.compare(delivery.email_expires_at, DateTime.utc_now()),
         true <- current?(delivery),
         {:ok, json} <-
           Crypto.open(
             context(delivery.system_purpose, delivery.system_key),
             delivery.email_payload
           ),
         {:ok, envelope} <- Jason.decode(json) do
      {1, _} =
        Repo.update_all(
          from(d in SystemDelivery, where: d.id == ^delivery.id),
          set: [status: "sending", updated_at: DateTime.utc_now()],
          inc: [email_attempts: 1]
        )

      {:ok, {:send, %{delivery | email_attempts: delivery.email_attempts + 1}, envelope}}
    else
      _ ->
        transition(delivery, "skipped", "expired_or_invalid", nil)
        {:ok, :ok}
    end
  end

  defp current?(%SystemDelivery{system_purpose: "challenge", system_key: id}),
    do: EmailChallenges.current?(id)

  defp current?(%SystemDelivery{email_guard: %{"invitation_id" => _} = guard}),
    do: EmailIdentity.invitation_current?(guard)

  defp current?(%SystemDelivery{email_guard: %{"workplace_challenge_id" => id}}),
    do: Ritmica.Workplace.challenge_current?(id)

  defp current?(%SystemDelivery{email_guard: %{"workplace_invitation_id" => id}}),
    do: Ritmica.Workplace.invitation_current?(id)

  defp current?(_), do: true

  defp delivery_result(delivery, {:accepted, provider_id}),
    do: transition(delivery, "accepted", "smtp_accepted", provider_id, "sending")

  defp delivery_result(%{email_attempts: attempts} = delivery, :temporary)
       when attempts < @max_attempts do
    transition(delivery, "pending", "smtp_temporary", nil, "sending")
    {:snooze, 30 * attempts}
  end

  defp delivery_result(delivery, :unknown),
    do: transition(delivery, "unknown", "smtp_outcome_unknown", nil, "sending")

  defp delivery_result(delivery, _),
    do: transition(delivery, "failed", "smtp_refused_or_unavailable", nil, "sending")

  defp transition(delivery, status, result, provider_id, from_status \\ nil) do
    origin = from_status || delivery.status

    changes = [
      status: status,
      provider_id: provider_id,
      email_result: result,
      updated_at: DateTime.utc_now()
    ]

    changes = if status == "pending", do: changes, else: [email_payload: nil] ++ changes

    Repo.update_all(
      from(d in SystemDelivery, where: d.id == ^delivery.id and d.status == ^origin),
      set: changes
    )

    :ok
  end

  def expire(id), do: expire(legacy_organization(id), id)

  def expire(org, id) do
    OrganizationJobs.transaction(org, fn -> {:ok, expire_delivery(id)} end)
    |> OrganizationJobs.result()
  end

  defp expire_delivery(id) do
    now = DateTime.utc_now()

    Repo.update_all(
      from(d in SystemDelivery,
        where: d.id == ^id and d.email_expires_at <= ^now and not is_nil(d.email_payload)
      ),
      set: [email_payload: nil]
    )

    :ok
  end

  # Reports reach this function through the authenticated Postbox bridge.
  def confirm_delivery(id, provider_id), do: report_delivery(id, provider_id, "delivered")

  def report_delivery(id, provider_id, status)
      when is_integer(id) and is_binary(provider_id) and provider_id != "" and
             status in ["delivered", "failed"] do
    report_delivery({legacy_organization(id), id}, provider_id, status)
  end

  def report_delivery({org, id}, provider_id, status)
      when is_integer(id) and is_binary(provider_id) and provider_id != "" and
             status in ["delivered", "failed"] do
    case apply_delivery_report(org, id, provider_id, status) do
      {:error, :organization_paused} ->
        args = %{
          "organization_id" => org,
          "delivery_id" => id,
          "provider_id" => provider_id,
          "status" => status
        }

        with {:ok, _} <- Oban.insert(__MODULE__.ReportWorker.new(args)), do: {:ok, :queued}

      result ->
        result
    end
  end

  @doc false
  def apply_delivery_report(org, id, provider_id, status) do
    OrganizationJobs.transaction(org, fn ->
      query = from(d in SystemDelivery, where: d.id == ^id)

      delivery =
        Repo.one(
          from(d in query,
            left_join: r in "notification_rules",
            on: r.id == d.rule_id,
            where: not is_nil(d.system_purpose) or r.channel == "email",
            lock: "FOR UPDATE OF n0"
          )
        )

      case delivery do
        %{status: state, provider_id: prior} when state in ["accepted", "unknown"] ->
          Repo.update!(
            Ecto.Changeset.change(delivery,
              status: status,
              provider_id: prior || provider_id,
              email_postbox_id: provider_id,
              email_result: "postbox_" <> status,
              email_payload: nil
            )
          )

          {:ok, :recorded}

        %{status: state} when state in ["sending", "pending"] ->
          {:error, :try_again}

        _ ->
          {:ok, :ignored}
      end
    end)
  end

  def delivery_key(delivery, org) do
    case Ecto.get_meta(delivery, :prefix) do
      "org_" <> _ when is_integer(org) -> {org, delivery.id}
      _ -> delivery.id
    end
  end

  defp legacy_organization(id) do
    Repo.one(
      from(r in "legacy_email_delivery_routes",
        prefix: "platform",
        where: r.delivery_id == ^id,
        select: r.organization_id
      )
    )
  end

  def message_id(id) when is_integer(id), do: signed_message_id(Integer.to_string(id))

  def message_id({org, id}) when is_integer(org) and is_integer(id),
    do: signed_message_id("org-#{org}-#{id}")

  defp signed_message_id(key) do
    signature =
      Crypto.digest("email:message-id", key) |> binary_part(0, 16) |> Base.encode16(case: :lower)

    "<" <> key <> "." <> signature <> "@mail.ritmica.pro>"
  end

  def from_message_id(value) do
    with true <- Crypto.configured?(),
         [_, key] <-
           Regex.run(
             ~r/\A<((?:org-[0-9]{1,19}-)?[0-9]{1,19})\.[a-f0-9]{32}@mail\.ritmica\.pro>\z/,
             value
           ),
         true <- Plug.Crypto.secure_compare(signed_message_id(key), value) do
      case String.split(key, "-") do
        ["org", org, id] ->
          with {:ok, org_id} <- message_id_integer(org),
               {:ok, delivery_id} <- message_id_integer(id),
               do: {:ok, {org_id, delivery_id}}

        [id] ->
          message_id_integer(id)
      end
    else
      _ -> nil
    end
  end

  defp message_id_integer(digits) do
    id = String.to_integer(digits)
    if id in 1..9_223_372_036_854_775_807, do: {:ok, id}
  end

  def mask(address) do
    [_, domain] = String.split(address, "@", parts: 2)
    "***@" <> domain
  end

  defp context(purpose, key), do: "mail:" <> purpose <> ":" <> key

  defmodule Worker do
    use Oban.Worker, queue: :notifications, max_attempts: 8

    @impl Oban.Worker
    def perform(%Oban.Job{
          args: %{"version" => 1, "organization_id" => org, "delivery_id" => id}
        }),
        do: Ritmica.Mail.process(org, id)

    def perform(%Oban.Job{args: %{"delivery_id" => id}}), do: Ritmica.Mail.process(id)
  end

  defmodule ReportWorker do
    use Oban.Worker,
      queue: :notifications,
      max_attempts: 20,
      unique: [period: :infinity, states: :incomplete]

    @impl Oban.Worker
    def perform(%Oban.Job{
          args: %{
            "organization_id" => org,
            "delivery_id" => id,
            "provider_id" => provider_id,
            "status" => status
          }
        }) do
      case Ritmica.Mail.apply_delivery_report(org, id, provider_id, status) do
        {:ok, _} -> :ok
        {:error, :organization_paused} -> {:snooze, 60}
        {:error, :try_again} -> {:snooze, 30}
        error -> error
      end
    end
  end

  defmodule Expiry do
    use Oban.Worker, queue: :notifications, max_attempts: 4

    @impl Oban.Worker
    def perform(%Oban.Job{
          args: %{"version" => 1, "organization_id" => org, "delivery_id" => id}
        }),
        do: Ritmica.Mail.expire(org, id)

    def perform(%Oban.Job{args: %{"delivery_id" => id}}), do: Ritmica.Mail.expire(id)
  end
end
