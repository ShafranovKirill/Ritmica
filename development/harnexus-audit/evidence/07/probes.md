# T01 · Три проверки на PostgreSQL

Исходники ebbcdf7. Запускать из корня только после проверки изолированной среды по [правилам передачи](../../relay.md). На этой машине на 14.12.2026 это ritmica-hn-test, 127.0.0.1:32769, схема 20261211001000. Временная копия использует setup, SQL Sandbox, адаптер fixture и вспомогательные функции [PaymentsTest](../../../../test/payments/payments_test.exs#L54). Подготовка формы относится только к локальным фикстурам. Реальные сообщения, платежи и публикация на демо не нужны.

```bash
(
  set -eu
  source /tmp/hn-env.sh
  test "$MIX_ENV:$POSTGRES_DB:$POSTGRES_HOST:$POSTGRES_PORT" = "test:ritmica_test:127.0.0.1:32769"
  test "$(docker port ritmica-hn-test 5432/tcp)" = "127.0.0.1:32769"
  file=test/payments/payments_test.exs
  test "$(git rev-parse --short=7 HEAD)" = ebbcdf7
  work=$(mktemp -d)
  {
    head -n 74 "$file"
    awk '/^```elixir$/{p=1; next} /^```$/{p=0} p' development/harnexus-audit/evidence/07/probes.md
    tail -n +75 "$file"
  } > "$work/audit_test.exs"
  mix test --max-cases 1 --only hn07 "$work/audit_test.exs"
)
```

Первая и вторая проверки фиксируют **текущее отклонение**. Их успешный прогон подтверждает воспроизведение. После исправления ожидания меняются. Третья проверяет совпадение всех 21 старта на дне фикстуры относительно текущей даты. Интервалы 11:00–11:30 и 16:00–17:00 созданы двумя визитами, на демо второй интервал занят группой.

```elixir
@tag :hn07
test "HN07 check published individual payment", %{s: s, trainer: p} = ctx do
  for {modes, label, time} <- [
        {["onsite"], "onsite", ~T[10:00:00]},
        {["online"], "online", ~T[12:00:00]}
      ] do
    {:ok, _} =
      Ritmica.Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{payment_modes: modes})

    if label == "onsite" do
      activate(ctx)
      {:ok, _} = Publication.save_draft(s.owner.id, s.org.id, %{})
      {:ok, _} = Ritmica.TestFixtures.publish_site(s.operator, s.owner, s.org)
    end

    path = "/public/#{s.org.slug}/form"
    resp = conn(:get, path) |> RitmicaWeb.Endpoint.call([])
    data = Jason.decode!(resp.resp_body)["data"]
    assert resp.status == 200
    assert [%{"available" => true}] = data["prepayment"]

    body =
      Jason.encode!(%{
        name: "Guest",
        phone: s.customer.phone,
        requests: [selection(s, moment(s, time), p)]
      })

    req =
      conn(:post, path <> "/bookings", body)
      |> Plug.Conn.put_req_header("content-type", "application/json")
      |> Plug.Conn.put_req_header("idempotency-key", "probe-" <> label)

    r = RitmicaWeb.Endpoint.call(req, [])
    result = Jason.decode!(r.resp_body)

    status =
      case result["data"] do
        ids when is_list(ids) -> {:bookings, length(ids)}
        %{"status" => state} -> state
        _ -> Map.keys(result)
      end

    assert r.status == 200
    assert Repo.aggregate(Event, :count) == 1
    assert Repo.aggregate(Attempt, :count) == if(label == "onsite", do: 0, else: 1)
    assert status == if(label == "onsite", do: {:bookings, 1}, else: "pending")
    visit = Repo.get_by!(Booking, starts_at: moment(s, time))
    assert visit.terms["prepayment_required"] == true and visit.terms["payment_modes"] == modes
    assert visit.price_minor == 150_000 and visit.status == :confirmed
    assert visit.payment_hold == (label == "online")
  end
end

@tag :hn07
test "HN07 contract job shapes" do
  for {worker, args} <- [
        {Ritmica.Notifications.Worker, %{"delivery_id" => 1}},
        {Ritmica.DataExchange.Worker, %{"file_id" => 1}},
        {Worker, %{"kind" => "shift", "id" => 1}}
      ] do
    assert {:cancel, :unsupported_job} = worker.perform(%Oban.Job{args: args})
  end
end

@tag :hn07
test "HN07 compare starts in Pro", %{s: s, trainer: p} do
  {:ok, _} =
    Ritmica.Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{
      duration_minutes: 60,
      buffer_before_minutes: 0,
      buffer_after_minutes: 0,
      booking_policy: %{"booking_step_minutes" => 15}
    })

  profile = Repo.get!(Organizations.OwnerSetup, s.org.id)
  Repo.update!(Ecto.Changeset.change(profile, setup_owner_id: s.owner.id, setup_step: :complete))
  rule(s, p, %{day: s.day, kind: :shift, starts_at: ~T[09:00:00], ends_at: ~T[18:00:00]})

  for {t, n} <- [{~T[11:00:00], 30}, {~T[16:00:00], 60}] do
    req = Map.put(selection(s, moment(s, t), p), :duration_minutes, n)

    {:ok, [_]} =
      Ritmica.Scheduling.BookingEditor.create(s.owner.id, s.org.id, "slot-#{n}", s.customer.id, [
        req
      ])
  end

  {:ok, _} = Publication.save_draft(s.owner.id, s.org.id, %{})
  {:ok, _} = Ritmica.TestFixtures.publish_site(s.operator, s.owner, s.org)

  path =
    "/public/#{s.org.slug}/form/availability?branch_id=#{s.branch.id}&service_id=#{s.service.id}&performer_id=#{p.id}&date=#{s.day}"

  r = conn(:get, path) |> RitmicaWeb.Endpoint.call([])
  assert r.status == 200
  pub = Jason.decode!(r.resp_body)["data"]["slots"]

  {:ok, plan} =
    Ritmica.Scheduling.Windows.slots(
      s.owner.id,
      s.org.id,
      s.branch.id,
      [s.service.id],
      [p.id],
      Date.range(s.day, s.day),
      nil
    )

  times =
    for m <- Enum.to_list(540..600//15) ++ Enum.to_list(690..900//15) ++ [1020],
        do: moment(s, Time.add(~T[00:00:00], m, :minute))

  assert Enum.map(plan, & &1.starts_at) == times
  assert Enum.map(pub, &elem(DateTime.from_iso8601(&1["starts_at"]), 1)) == times
end
```
