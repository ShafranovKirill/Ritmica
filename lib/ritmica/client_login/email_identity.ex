defmodule Ritmica.EmailIdentity do
  @moduledoc "Client email credentials scoped to an existing public browser flow."
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{ClientLogin, EmailAudit, EmailChallenges, Identity, Mail, OrganizationJobs, Repo}
  alias Ritmica.ClientLogin.Credential
  alias Ritmica.Identity.{Account, Invitation}
  alias Ritmica.Mail.Crypto

  defmodule EmailCredential do
    @moduledoc false
    use Ecto.Schema

    @schema_prefix "public"
    schema "client_email_credentials" do
      field(:account_id, :id)
      field(:address, :string, redact: true)
      field(:normalized, :string, redact: true)
      field(:version, Ecto.UUID)
      field(:verified_at, :utc_datetime_usec)
      field(:revoked_at, :utc_datetime_usec)
      timestamps(type: :utc_datetime_usec)
    end
  end

  defmodule Replacement do
    @moduledoc false
    use Ecto.Schema

    @primary_key {:flow_id, :id, autogenerate: false}
    schema "client_email_changes" do
      field(:account_id, :id)
      field(:credential_version, Ecto.UUID)
      field(:new_address, :string, redact: true)
      field(:normalized, :string, redact: true)
      field(:approved, :boolean)
      field(:expires_at, :utc_datetime_usec)
      field(:operation, Ecto.UUID)
    end
  end

  @purposes %{
    "register" => "email_register",
    "login" => "email_login",
    "recover" => "email_recover",
    "link" => "email_link",
    "change_old" => "email_change_old",
    "change_new" => "email_change_new"
  }
  @anonymous ~w(register login recover)
  @fresh_seconds 600

  def address(account_id) when is_integer(account_id) do
    case credential_for(account_id) do
      %EmailCredential{} = credential -> Map.take(credential, [:address, :version])
      nil -> nil
    end
  end

  def address(_), do: nil

  def request(form, token, %{"purpose" => purpose} = attrs, ip)
      when is_map_key(@purposes, purpose) do
    with_enabled(form, token, :active, fn flow ->
      with :ok <- authorize_purpose(flow, purpose),
           do: issue(flow, purpose, attrs, ip)
    end)
    |> EmailChallenges.audit_rate_limit(form, token, @purposes[purpose])
  end

  def request(_, _, _, _), do: {:error, :invalid_input}

  def confirm(form, token, %{"purpose" => purpose, "id" => id, "code" => code})
      when is_map_key(@purposes, purpose) do
    with_enabled(form, token, :active, fn flow ->
      case authorize_purpose(flow, purpose) do
        :ok ->
          EmailChallenges.verify(scope(flow), @purposes[purpose], id, code, fn attempt ->
            finish(flow, purpose, attempt)
          end)

        {:error, _} ->
          {:error, :invalid_code}
      end
    end)
  end

  def confirm(_, _, _), do: {:error, :invalid_code}

  def profile(form, token), do: profile(form, token, :active)
  def recovery_profile(form, token), do: profile(form, token, :recovery)

  def complete_recovery(form, token) do
    with_enabled(form, token, :recovery, fn flow ->
      with {:ok, account} <- lock_account(flow),
           %EmailCredential{} <- credential_for(account.id),
           {:ok, account} <- revoke_other_sessions(account),
           {:ok, _} <- audit(flow, account.id, nil, "email_recover", "completed") do
        ClientLogin.rotate_client_session(flow, account, "booking")
      else
        nil -> {:error, :not_found}
        error -> error
      end
    end)
  end

  def revoke(form, token) do
    with_enabled(form, token, :active, fn flow ->
      with :ok <- authorize_purpose(flow, "revoke"),
           true <- flow.authentication_method in [:phone, :vk, :telegram],
           {:ok, account} <- lock_account(flow),
           %EmailCredential{} = credential <- credential_for(account.id),
           {:ok, _} <- Repo.update(change(credential, revoked_at: DateTime.utc_now())),
           {:ok, account} <- revoke_other_sessions(account),
           {:ok, _} <- audit(flow, account.id, credential.version, "email_revoke", "completed") do
        ClientLogin.rotate_client_session(flow, account, "booking", flow.authentication_method)
      else
        false -> {:error, :recent_authentication_required}
        nil -> {:error, :not_found}
        error -> error
      end
    end)
  end

  def remove_method(form, token, raw_id) do
    with_enabled(form, token, :active, fn flow ->
      with :ok <- authorize_purpose(flow, "remove_method"),
           true <- flow.authentication_method == :email,
           {:ok, account} <- lock_account(flow),
           %EmailCredential{} = credential <- credential_for(account.id),
           {:ok, id} <- Ecto.Type.cast(:id, raw_id),
           true <- is_integer(id) and id in 1..9_223_372_036_854_775_807,
           {1, _} <-
             Repo.delete_all(
               from(c in Credential,
                 where:
                   c.id == ^id and c.account_id == ^account.id and
                     c.organization_id == ^flow.organization_id
               )
             ),
           {:ok, account} <- revoke_other_sessions(account),
           {:ok, _} <-
             audit(flow, account.id, credential.version, "client_method_remove", "completed") do
        ClientLogin.rotate_client_session(flow, account, "booking")
      else
        {:error, _} = error -> error
        _ -> {:error, :not_found}
      end
    end)
  end

  @doc false
  def invitation_current?(%{"invitation_id" => id, "email_version" => version}) do
    Repo.exists?(
      from(i in Invitation,
        join: e in EmailCredential,
        on: i.account_id == e.account_id,
        where:
          i.id == ^id and is_nil(i.revoked_at) and is_nil(i.accepted_at) and
            i.expires_at > ^DateTime.utc_now() and e.version == ^version and is_nil(e.revoked_at)
      )
    )
  end

  def invitation_current?(_), do: false

  @doc false
  def invite(invitation, token, organization) do
    with %{address: email, version: version} <- address(invitation.account_id),
         true <- Crypto.configured?(),
         url when is_binary(url) <- Application.get_env(:ritmica, :staff_invitation_url),
         %URI{scheme: "https", host: host} = uri when is_binary(host) <- URI.parse(url) do
      link = uri |> URI.append_query(URI.encode_query(%{token: token})) |> URI.to_string()
      organization_name = organization.name
      deadline = invitation_deadline(invitation, organization)
      profile = Ritmica.Permissions.profile(invitation)

      role =
        Ritmica.Permissions.custom_name(profile, organization.role_policies) ||
          invitation_role(profile)

      subject = "Вас пригласили в кабинет Ritmica"

      body =
        "Организация: #{organization_name}. Роль: #{role}. Приглашение действует до #{deadline}."

      text = body <> "\nПримите приглашение после входа в кабинет: " <> link
      html = "<p>#{escape(body)}</p><p><a href=\"#{escape(link)}\">Принять приглашение</a></p>"

      Mail.enqueue("staff_invitation", to_string(invitation.id), email, subject, text, html,
        expires_at: invitation.expires_at,
        guard: %{"invitation_id" => invitation.id, "email_version" => version}
      )
    else
      _ -> {:ok, :manual}
    end
  end

  defp invitation_role(:owner), do: "владелец организации"
  defp invitation_role(:admin), do: "управляющий"
  defp invitation_role(:performer), do: "сотрудник"
  defp invitation_role(:reception), do: "координатор записи"

  defp invitation_deadline(invitation, organization) do
    zone =
      Repo.one(
        from(b in Ritmica.Organizations.Branch,
          where: b.organization_id == ^organization.id,
          order_by: b.id,
          limit: 1,
          select: b.time_zone
        )
      ) || "Etc/UTC"

    local = DateTime.shift_zone!(invitation.expires_at, zone)
    Calendar.strftime(local, "%d.%m.%Y %H:%M") <> " (#{zone})"
  end

  defp issue(flow, "change_old", attrs, ip) do
    with true <- Crypto.configured?(),
         {:ok, _} <- lock_account(flow),
         %EmailCredential{} = credential <- credential_for(flow.account_id),
         {:ok, candidate, normalized} <- EmailChallenges.parse(attrs["email"]),
         true <- credential.normalized != normalized do
      approved =
        attrs["use_linked_method"] == true and
          flow.authentication_method in [:phone, :vk, :telegram]

      with {:ok, operation} <- prepare_change(flow, credential, candidate, normalized, approved) do
        if operation.approved do
          issue_new_address(flow, operation, ip)
        else
          with {:ok, response} <-
                 EmailChallenges.issue(
                   scope(flow),
                   @purposes["change_old"],
                   credential.address,
                   ip,
                   true,
                   %{"operation" => operation.operation}
                 ) do
            {:ok, Map.put(response, :purpose, "change_old")}
          end
        end
      end
    else
      result when result in [nil, false] -> {:error, :email_change_failed}
      error -> error
    end
  end

  defp issue(flow, "change_new", _, ip) do
    with {:ok, _} <- lock_account(flow),
         {:ok, operation} <- active_change(flow),
         true <- operation.approved do
      issue_new_address(flow, operation, ip)
    else
      false -> {:error, :email_change_failed}
      error -> error
    end
  end

  defp issue(flow, purpose, attrs, ip) do
    with {:ok, original, normalized} <- EmailChallenges.parse(attrs["email"]),
         :ok <- lock_issuer(flow, purpose, normalized) do
      credential = credential_for_address(normalized)
      {send?, context, recipient} = destination(purpose, flow.account_id, credential, original)
      EmailChallenges.issue(scope(flow), @purposes[purpose], recipient, ip, send?, context)
    end
  end

  defp issue_new_address(flow, operation, ip) do
    with {:ok, encrypted} <- Base.decode64(operation.new_address),
         {:ok, address} <- Crypto.open("email-change:" <> operation.operation, encrypted),
         {:ok, normalized} <- EmailChallenges.normalize(address) do
      occupied? = not is_nil(credential_for_address(normalized))

      with {:ok, response} <-
             EmailChallenges.issue(
               scope(flow),
               @purposes["change_new"],
               address,
               ip,
               not occupied?,
               %{"operation" => operation.operation}
             ) do
        {:ok, Map.put(response, :purpose, "change_new")}
      end
    end
  end

  defp destination("register", _, credential, original),
    do: {is_nil(credential), %{}, original}

  defp destination("link", _, nil, original), do: {true, %{}, original}

  defp destination("link", account, credential, _),
    do: {credential.account_id == account, %{}, credential.address}

  defp destination(_, _, %EmailCredential{} = credential, _) do
    context = %{
      "version" => credential.version,
      "target_account_id" => credential.account_id
    }

    {true, context, credential.address}
  end

  defp destination(_, _, nil, original), do: {false, %{}, original}

  defp lock_issuer(%{account_id: account_id} = flow, _, _) when is_integer(account_id) do
    with {:ok, _} <- lock_account(flow), do: :ok
  end

  defp lock_issuer(_, purpose, normalized) when purpose in ["login", "recover"] do
    case credential_for_address(normalized) do
      %EmailCredential{account_id: id} ->
        with {:ok, _} <- lock_account(id), do: :ok

      nil ->
        :ok
    end
  end

  defp lock_issuer(_, _, _), do: :ok

  defp finish(flow, "register", %{id: id, address: normalized, original_address: original}) do
    lock_address(normalized)

    if credential_for_address(normalized) do
      with {:ok, _} <- audit(flow, nil, id, "email_register", "conflict"),
           do: {:ok, {:rejected, :invalid_code}}
    else
      with {:ok, account} <- Identity.create_account(%{name: "Клиент"}),
           {:ok, _} <- put_address(account.id, normalized, original),
           {:ok, _} <- audit(flow, account.id, id, "email_register", "completed") do
        ClientLogin.rotate_client_session(flow, account, "booking")
      end
    end
  end

  defp finish(flow, "link", %{id: id, address: normalized, original_address: original}) do
    with {:ok, account} <- lock_account(flow),
         :ok <- link_address(account.id, normalized, original),
         {:ok, _} <- audit(flow, account.id, id, "email_link", "completed") do
      {:ok, %{verified: true, email: mask(original)}}
    else
      {:error, :email_change_failed} ->
        with {:ok, _} <- audit(flow, flow.account_id, id, "email_link", "conflict"),
             do: {:ok, {:rejected, :email_change_failed}}

      error ->
        error
    end
  end

  defp finish(flow, purpose, %{id: id, address: address, context: context})
       when purpose in ["login", "recover"] do
    with %{"version" => version, "target_account_id" => account_id} <- context,
         {:ok, account} <- lock_account(account_id),
         %EmailCredential{normalized: ^address, version: ^version} <-
           credential_for(account_id),
         {:ok, _} <- audit(flow, account.id, id, @purposes[purpose], "authenticated") do
      if purpose == "recover",
        do: ClientLogin.rotate_client_session(flow, account, "email_recovery"),
        else: ClientLogin.rotate_client_session(flow, account, "booking")
    else
      _ -> {:error, :invalid_code}
    end
  end

  defp finish(flow, "change_old", %{address: address, context: context}) do
    with {:ok, account} <- lock_account(flow),
         {:ok, operation} <- active_change(flow, context),
         %EmailCredential{normalized: ^address, version: version} <-
           credential_for(account.id),
         true <- version == operation.credential_version,
         {:ok, _} <- Repo.update(change(operation, approved: true)),
         {:ok, _} <- audit(flow, account.id, operation.operation, "email_change", "old_confirmed") do
      {:ok, %{verified: true, next: "change_new"}}
    else
      _ -> {:error, :invalid_code}
    end
  end

  defp finish(flow, "change_new", %{
         address: address,
         original_address: original,
         context: context
       }) do
    with {:ok, account} <- lock_account(flow),
         {:ok, operation} <- active_change(flow, context),
         true <- operation.approved and operation.normalized == candidate_key(address),
         %EmailCredential{} = old <- credential_for(account.id),
         true <- old.version == operation.credential_version,
         :ok <- available_address(address),
         {:ok, _} <- Repo.update(change(old, revoked_at: DateTime.utc_now())),
         {:ok, _} <- put_address(account.id, address, original),
         {:ok, account} <- revoke_other_sessions(account),
         {:ok, _} <- Repo.delete(operation),
         :ok <- notify_addresses(old.address, original, operation.operation),
         {:ok, _} <- audit(flow, account.id, operation.operation, "email_change", "completed") do
      ClientLogin.rotate_client_session(flow, account, "booking")
    else
      result when result in [nil, false] -> {:error, :invalid_code}
      {:error, :email_change_failed} -> {:ok, {:rejected, :email_change_failed}}
      error -> error
    end
  end

  defp credential_for(account_id) do
    Repo.one(
      from(e in EmailCredential, where: e.account_id == ^account_id and is_nil(e.revoked_at))
    )
  end

  defp credential_for_address(normalized) do
    Repo.one(
      from(e in EmailCredential, where: e.normalized == ^normalized and is_nil(e.revoked_at))
    )
  end

  defp put_address(account_id, normalized, original) do
    %EmailCredential{account_id: account_id}
    |> change(
      address: original,
      normalized: normalized,
      version: Ecto.UUID.generate(),
      verified_at: DateTime.utc_now()
    )
    |> unique_constraint(:normalized, name: :client_email_credentials_normalized_index)
    |> unique_constraint(:account_id, name: :client_email_credentials_account_id_index)
    |> Repo.insert()
  end

  defp link_address(account_id, normalized, original) do
    case credential_for(account_id) do
      %EmailCredential{normalized: ^normalized} ->
        :ok

      nil ->
        with :ok <- available_address(normalized),
             {:ok, _} <- put_address(account_id, normalized, original),
             do: :ok

      _ ->
        {:error, :email_change_failed}
    end
  end

  defp available_address(normalized) do
    lock_address(normalized)

    if credential_for_address(normalized),
      do: {:error, :email_change_failed},
      else: :ok
  end

  defp lock_address(address) do
    Repo.query!(
      "SELECT pg_advisory_xact_lock(hashtextextended($1, 0))",
      ["client-email:credential:" <> address],
      log: false
    )

    :ok
  end

  defp prepare_change(flow, credential, address, normalized, approved) do
    key = candidate_key(normalized)

    case active_change(flow) do
      {:ok, %{normalized: ^key, credential_version: version} = operation}
      when version == credential.version ->
        if approved and not operation.approved,
          do: Repo.update(change(operation, approved: true)),
          else: {:ok, operation}

      _ ->
        previous = Repo.get(Replacement, flow.id) || %Replacement{flow_id: flow.id}
        id = Ecto.UUID.generate()
        expires_at = DateTime.add(DateTime.utc_now(), 2 * @fresh_seconds)
        encrypted = Crypto.seal("email-change:" <> id, address) |> Base.encode64()

        with {:ok, operation} <-
               Repo.insert_or_update(
                 change(previous,
                   account_id: flow.account_id,
                   credential_version: credential.version,
                   new_address: encrypted,
                   normalized: key,
                   approved: approved,
                   expires_at: expires_at,
                   operation: id
                 )
               ),
             {:ok, _} <-
               Oban.insert(
                 __MODULE__.Expiry.new(OrganizationJobs.args(flow.organization_id, :id, id),
                   scheduled_at: expires_at
                 )
               ) do
          {:ok, operation}
        end
    end
  end

  defp candidate_key(normalized) do
    Crypto.digest("email-change:candidate", normalized) |> Base.encode16(case: :lower)
  end

  defp active_change(flow) do
    now = DateTime.utc_now()

    case Repo.get(Replacement, flow.id) do
      %Replacement{account_id: account, expires_at: expires_at} = operation
      when account == flow.account_id ->
        if DateTime.compare(expires_at, now) == :gt,
          do: {:ok, operation},
          else: {:error, :email_change_failed}

      _ ->
        {:error, :email_change_failed}
    end
  end

  defp active_change(flow, %{"operation" => id}) do
    case active_change(flow) do
      {:ok, %{operation: ^id} = operation} -> {:ok, operation}
      _ -> {:error, :invalid_code}
    end
  end

  defp active_change(_, _), do: {:error, :invalid_code}

  defp profile(form, token, mode) do
    with_enabled(form, token, mode, fn flow ->
      if flow.account_id do
        destination = address(flow.account_id)

        {:ok,
         %{
           email: if(destination, do: mask(destination.address)),
           methods: methods(flow),
           recovery: mode == :recovery
         }}
      else
        {:error, :contact_required}
      end
    end)
  end

  defp methods(flow) do
    Repo.all(
      from(c in Credential,
        where: c.account_id == ^flow.account_id and c.organization_id == ^flow.organization_id,
        order_by: c.provider,
        select: {c.id, c.provider, c.subject}
      )
    )
    |> Enum.map(fn
      {id, :phone, phone} ->
        %{id: id, provider: :phone, hint: "***" <> String.slice(phone, -2, 2)}

      {id, provider, _} ->
        %{id: id, provider: provider}
    end)
  end

  defp lock_account(%{account_id: id, session_version: version}) do
    case lock_account(id) do
      {:ok, %{client_session_version: ^version}} = result -> result
      _ -> {:error, :not_found}
    end
  end

  defp lock_account(id) when is_integer(id) do
    case Repo.one(from(a in Account, where: a.id == ^id, lock: "FOR NO KEY UPDATE")) do
      nil -> {:error, :not_found}
      account -> {:ok, account}
    end
  end

  defp revoke_other_sessions(account) do
    EmailChallenges.revoke(account.id)

    Repo.update(change(account, client_session_version: account.client_session_version + 1))
  end

  defp notify_addresses(previous, current, operation) do
    subject = "Адрес входа в Ritmica изменён"
    time = Calendar.strftime(DateTime.utc_now(), "%d.%m.%Y %H:%M UTC")

    text =
      "Время операции: #{time}. Новый адрес: #{mask(current)}. " <>
        "Если вы не меняли адрес, откройте Ritmica и обратитесь в поддержку."

    html = "<p>#{escape(text)}</p>"

    with {:ok, _} <-
           Mail.enqueue("email_changed", operation <> ":old", previous, subject, text, html),
         {:ok, _} <-
           Mail.enqueue("email_changed", operation <> ":new", current, subject, text, html),
         do: :ok
  end

  defp audit(flow, account, operation, purpose, outcome),
    do: EmailAudit.record(account, flow.organization_id, operation, purpose, outcome)

  defp scope(flow) do
    %{flow_id: flow.id, account_id: flow.account_id, organization_id: flow.organization_id}
  end

  defp authorize_purpose(%{account_id: nil}, purpose) when purpose in @anonymous, do: :ok

  defp authorize_purpose(%{account_id: id, authenticated_at: %DateTime{} = timestamp}, purpose)
       when is_integer(id) and purpose not in @anonymous do
    if DateTime.diff(DateTime.utc_now(), timestamp) <= @fresh_seconds,
      do: :ok,
      else: {:error, :recent_authentication_required}
  end

  defp authorize_purpose(_, _), do: {:error, :recent_authentication_required}

  defp with_enabled(form, token, mode, fun) do
    result =
      ClientLogin.with_flow(
        form,
        token,
        fn flow, organization, content ->
          if content["email_login"] == true do
            with {:ok, page, _} <- Ritmica.ClientLogin.Session.active_form(flow) do
              alias Ritmica.Publication.PublishedForm

              case PublishedForm.return_to(organization.slug, content, flow.return_to, page) do
                {:ok, _} ->
                  fun.(flow)

                _ ->
                  fun.(%{flow | return_to: PublishedForm.permanent_path(organization.slug, page)})
              end
            end
          else
            {:error, :provider_disabled}
          end
        end,
        mode
      )

    case result do
      {:ok, {:rejected, reason}} -> {:error, reason}
      _ -> result
    end
  end

  defp mask(address) do
    [name, domain] = String.split(address, "@", parts: 2)
    String.first(name) <> "***@" <> domain
  end

  defp escape(value), do: Plug.HTML.html_escape(value)

  defmodule Expiry do
    @moduledoc false
    use Oban.Worker, queue: :notifications

    @impl Oban.Worker
    def perform(%Oban.Job{args: %{"version" => 1, "organization_id" => org, "id" => id}}),
      do: expire(org, id)

    def perform(%Oban.Job{args: %{"id" => id}}) do
      org =
        Repo.one(
          from(r in Replacement,
            join: f in Ritmica.ClientLogin.Flow,
            on: r.flow_id == f.id,
            where: r.operation == ^id,
            select: f.organization_id
          ),
          prefix: "public"
        )

      if org, do: expire(org, id), else: :ok
    end

    defp expire(org, id) do
      OrganizationJobs.transaction(org, fn ->
        now = DateTime.utc_now()

        Repo.delete_all(
          from(r in Replacement, where: r.operation == ^id and r.expires_at <= ^now)
        )

        {:ok, :ok}
      end)
      |> OrganizationJobs.result()
    end
  end
end
