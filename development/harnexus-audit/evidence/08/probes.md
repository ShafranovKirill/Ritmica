# Повтор проверок 08

Версия ebbcdf7. Запуск из корня только на изолированной тестовой базе после [проверки окружения](../../relay.md). Сценарии создают фикстуры. LiveView и цикл работают в SQL Sandbox. В тесте очистки меняется версия маршрута одной временной студии в пределах откатываемой транзакции. Не выполнять на демо. Для запуска блоков ниже достаточно следующих команд.

```bash
(
  set -eu
  source /tmp/hn-env.sh
  test "$MIX_ENV:$POSTGRES_DB:$POSTGRES_HOST:$POSTGRES_PORT" = test:ritmica_test:127.0.0.1:32769
  test "$(docker port ritmica-hn-test 5432/tcp)" = 127.0.0.1:32769
  work=$(mktemp -d)
  file=development/harnexus-audit/evidence/08/probes.md
  awk '/^```elixir$/{n++;copy=1;next} /^```$/{copy=0} copy && n==1' "$file" > "$work/cycle.exs"
  awk '/^```elixir$/{n++;copy=1;next} /^```$/{copy=0} copy && n==2' "$file" > "$work/hn08_test.exs"
  awk '/^```javascript$/{copy=1;next} /^```$/{copy=0} copy' "$file" > "$work/hooks.mjs"
  mix run "$work/cycle.exs"
  mix test --max-cases 1 "$work/hn08_test.exs"
  node "$work/hooks.mjs"
)
```

## Цикл

Кортеж содержит режим, действие, число доступных из двух стартов, затем число строк журнала, истории, реестра и обзора. Сверяются также значения полей. В обоих режимах получены 2/0/0/0/0 → 1/1/1/1/1 → 1/1/2/2/1 → 2/1/2/2/0.

```elixir
import Ritmica.SchedulingFixtures
alias Ritmica.{Repo, Bookings, Scheduling, NetworkRecords}
alias Ritmica.Scheduling.{Journal, Windows, BranchDay}
true = Mix.env() == :test and Repo.config()[:database] == "ritmica_test"
:ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)

for mode <- [:pro, :master] do
  s =
    if mode == :pro,
      do: studio("hn-eight-pro"),
      else: provisioned_studio("hn-eight-master", :master)

  p = performer(s)
  {u, o, b, d} = {s.owner.id, s.org.id, s.branch.id, s.day}

  if mode == :pro do
    shift(s, p)
  else
    rows = [
      %{
        kind: :open,
        service_ids: [s.service.id],
        performer_id: p.id,
        starts_at: moment(s, ~T[09:00:00]),
        ends_at: moment(s, ~T[16:00:00])
      }
    ]

    {:ok, plan} = Windows.preview(u, o, b, rows)
    {:ok, [_]} = Windows.apply(u, o, b, rows, plan, "open")
  end

  [x, y] = Enum.map([~T[10:00:00], ~T[12:00:00]], &moment(s, &1))

  check = fn step, free, journal, history, upcoming ->
    {:ok, %{slots: slots}} = Scheduling.availability(u, o, b, s.service.id, d)
    ^free = for t <- [x, y], Enum.any?(slots, &(&1.starts_at == t)), do: t
    {:ok, js} = Journal.list(u, o, b, d, :day)
    {:ok, hs} = Journal.customer_history(u, o, s.customer.id)

    {:ok, %{rows: ns}} =
      NetworkRecords.list(u, o, :records, %{
        "starts_on" => to_string(d),
        "ends_on" => to_string(d)
      })

    {:ok, %{upcoming: us, pending: []}} =
      BranchDay.read(u, o, b, :visits, moment(s, ~T[09:00:00]))

    tuple = &{&1.id, &1.starts_at, &1.status}
    ^journal = Enum.map(js, &tuple.(&1.booking))
    ^history = Enum.map(hs, tuple) |> Enum.sort()
    ^history = Enum.map(ns, tuple) |> Enum.sort()
    ^upcoming = Enum.map(us, &{&1.id, &1.starts_at})
    true = Enum.all?(Enum.map(js, & &1.booking) ++ hs ++ us, &(&1.performer_id == p.id))
    IO.inspect({mode, step, length(free), length(js), length(hs), length(ns), length(us)})
  end

  check.(:initial, [x, y], [], [], [])
  {:ok, [a]} = Bookings.book(u, o, "book", s.customer.id, [selection(s, x, p)])
  ca = {a, x, :confirmed}
  check.(:book, [y], [ca], [ca], [{a, x}])
  {:ok, [b2]} = Bookings.reschedule(u, o, "move", a, selection(s, y, p))
  cb = {b2, y, :confirmed}
  da = {a, x, :cancelled}
  check.(:move, [x], [cb], Enum.sort([da, cb]), [{b2, y}])
  {:ok, [^b2]} = Bookings.cancel(u, o, "cancel", b2, "audit")
  db = {b2, y, :cancelled}
  check.(:cancel, [x, y], [db], Enum.sort([da, db]), [])
end

:ok = Ecto.Adapters.SQL.Sandbox.checkin(Repo)
```

## LiveView и очистка

Четыре диагностики фиксируют текущее поведение, включая отклонения. Уведомления Oban переданы напрямую процессу, PubSub настоящий. Новый mount имитирует смену процесса. Повтор входных данных формы задан явно. Состояние сокета в браузере здесь не меняется.

```elixir
defmodule Ritmica.HN08Test do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]
  alias Ritmica.Scheduling.{Windows, Visit}
  alias Ritmica.{Bookings, Repo}
  @endpoint RitmicaWeb.Endpoint
  setup do: capture_workplace_mail()

  test "windows listener and schedule fallback" do
    s = studio("audit-eight-windows")
    p = performer(s)
    shift(s, p)
    o = s.org.id
    b = s.branch.id

    path =
      "/admin/organizations/#{o}/branches/#{b}/journal?mode=windows&day=#{s.day}&window_service=#{s.service.id}"

    conn = staff_conn(s.owner, "audit-eight@example.test")
    {:ok, v, _} = live(conn, path)
    assert has_element?(v, ".window-starts span", "10:00")
    refute Windows.topic(o, b) in Registry.keys(Ritmica.PubSub, v.pid)

    {:ok, [_]} =
      Bookings.book(s.owner.id, o, "first", s.customer.id, [
        selection(s, moment(s, ~T[10:00:00]), p)
      ])

    Phoenix.PubSub.broadcast(Ritmica.PubSub, Windows.topic(o, b), :visit_changed)
    assert has_element?(v, ".window-starts span", "10:00")
    send(v.pid, {:notification, :journal_schedule, %{"org" => o, "branch" => b + 1}})
    assert has_element?(v, ".window-starts span", "10:00")
    send(v.pid, {:notification, :journal_schedule, %{"org" => o}})
    refute has_element?(v, ".window-starts span", "10:00")
    {:ok, next, _} = live(conn, path)
    refute Windows.topic(o, b) in Registry.keys(Ritmica.PubSub, next.pid)
    assert has_element?(next, "#window-service-filter input[value='#{s.service.id}'][checked]")
    refute has_element?(next, ".window-starts span", "10:00")
  end

  test "open visit after cancellation vs fresh read" do
    s = studio("audit-eight-open")
    p = performer(s)
    shift(s, p)
    o = s.org.id

    {:ok, [id]} =
      Bookings.book(s.owner.id, o, "first", s.customer.id, [
        selection(s, moment(s, ~T[10:00:00]), p)
      ])

    path = "/admin/organizations/#{o}/visits/#{id}?day=#{s.day}"
    conn = staff_conn(s.owner, "audit-open@example.test")
    {:ok, v, _} = live(conn, path)
    assert Visit.topic(o, id) in Registry.keys(Ritmica.PubSub, v.pid)
    {:ok, [^id]} = Bookings.cancel(s.owner.id, o, "cancel", id, "audit")
    assert {:ok, %{status: :cancelled}} = Visit.get(s.owner.id, o, id)
    send(v.pid, {:notification, :journal_schedule, %{"org" => o}})
    refute has_element?(v, "#visit-sheet [data-status=cancelled]")
    assert has_element?(v, "#visit-sheet [data-status=waiting]", "Ожидается")
    {:ok, fresh, _} = live(conn, path)
    assert has_element?(fresh, "#visit-sheet [data-status=cancelled]", "Отменён")
    Phoenix.PubSub.broadcast(Ritmica.PubSub, Visit.topic(o, id), :visit_changed)
    assert has_element?(v, "#visit-sheet [data-status=cancelled]", "Отменён")
  end

  test "fresh LiveView clears move preview and accepts recovered form values" do
    s = studio("audit-eight-preview")
    p = performer(s)
    shift(s, p)
    o = s.org.id

    {:ok, [id]} =
      Bookings.book(s.owner.id, o, "first", s.customer.id, [
        selection(s, moment(s, ~T[10:00:00]), p)
      ])

    path = "/admin/organizations/#{o}/branches/#{s.branch.id}/journal?day=#{s.day}&view=day"
    conn = staff_conn(s.owner, "audit-preview@example.test")
    {:ok, v, _} = live(conn, path)

    render_hook(with_target(v, "#journal-move-editor"), "calendar-move", %{
      "id" => to_string(id),
      "starts" => "#{s.day}T12:00:00",
      "staff_id" => to_string(p.id)
    })

    assert has_element?(v, "#journal-move-confirm")
    {:ok, fresh, _} = live(conn, path)
    refute has_element?(fresh, "#journal-move-confirm")
    assert Repo.get!(Ritmica.Scheduling.Booking, id).starts_at == moment(s, ~T[10:00:00])
    path = path <> "&new=1"

    for _ <- 1..2 do
      {:ok, edit, _} = live(conn, path)

      render_change(form(edit, "#new-journal-entry-form", entry: %{name: "HN08"}), %{
        "_target" => ["entry", "name"]
      })

      send(edit.pid, {:notification, :journal_schedule, %{"org" => o}})
      assert has_element?(edit, "#new-journal-entry-form input[name='entry[name]'][value='HN08']")
      assert has_element?(edit, "#new-journal-entry-form [name='entry[day]'][value='#{s.day}']")
    end
  end

  test "unsupported studio version is invisible in cleanup worker results" do
    s = provisioned_studio("audit-eight-cleanup")
    id = s.org.id

    %{num_rows: 1} =
      Repo.query!(
        "UPDATE platform.organization_routes SET schema_version = 99 WHERE organization_id = $1",
        [id]
      )

    assert {:error, :unsupported_organization_schema} =
             Ritmica.OrganizationStorage.run(id, fn -> {:ok, :read} end)

    assert :ok = Ritmica.Undo.Prune.perform(%Oban.Job{args: %{"after_organization_id" => id - 1}})
    assert :ok = Ritmica.Publication.MediaPrune.perform(%Oban.Job{})
  end
end
```

## Клиентские обработчики

Используется исходный код двух модулей. Объекты DOM, хранилище и доставка события подменены. Вызовы disconnected и reconnected явные. Проверяются область черновика, ключ, число повторов и завершение после подтверждения.

```javascript
import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
const hook = async file => import("data:text/javascript;base64," +
  readFileSync("priv/static/workplace/" + file + ".js").toString("base64"));
const {commentDraft, clearDrafts} = await hook("comment-draft");
const {bookingEditor} = await hook("booking-editor");
const records = new Map();
globalThis.sessionStorage = {
  setItem: (k,v) => records.set(k,v), getItem: k => records.get(k) ?? null,
  removeItem: k => records.delete(k)
};
globalThis.window = new EventTarget();
Object.defineProperty(globalThis, "navigator", {value: {onLine: true}, configurable:true});
globalThis.location = {pathname: "/journal", search: "?day=1&new=1"};
const sent = [];
function mount(obj, draft = "a/o/v") {
  const events = {};
  const el = Object.assign(new EventTarget(), {
    dataset: {draft, actor:"a", org:"o", currentRevision:"1", serverRevision:"1", savedComment:""},
    elements: {comment:{value:""},revision:{value:"1"},key:{value:"k"}},
    toggleAttribute(){}, querySelector(){return {}}, closest(){return {querySelector(){return null}}}
  });
  const h = {...obj, el, events, handleEvent(k,f){events[k]=f},
    pushEventTo(_,k,v){sent.push([k,v])}};
  h.mounted();
  return h;
}
let c = mount(commentDraft);
c.el.elements.comment.value = "draft";
c.captureDraft();
c.disconnected();
c.reconnected();
assert.equal(sent.length,0);
c.destroyed();
clearDrafts();
c = mount(commentDraft);
assert.equal(c.el.elements.comment.value,"draft");
assert.equal(mount(commentDraft,"a/o/other").el.elements.comment.value,"");
c.submitDraft({});
c.disconnected();
c.reconnected();
c.reconnected();
assert.deepEqual(sent.splice(0), [["save-comment",{comment:"draft",revision:"1",key:"k"}]]);
c.events["visit:saved"]({key:"k",next_key:"k2",revision:"2",comment:"draft"});
c.disconnected();
c.reconnected();
assert.equal(records.size,0);
assert.equal(sent.length,0);
const b = mount(bookingEditor);
const fields = new FormData();
fields.set("key","booking");
fields.set("operation","book");
fields.set("entry[name]","draft");
globalThis.FormData = class {constructor(){return fields}};
b.submit({target:{}});
b.disconnected();
b.reconnected();
b.reconnected();
assert.equal(sent.length,1);
assert.equal(sent[0][1].entry.name,"draft");
assert.equal(sent[0][1].key,"booking");
b.events["journal:entry-result"]({key:"booking"});
b.disconnected();
b.reconnected();
assert.equal(sent.length,1);
b.submit({target:{}});
location.search="?day=2&new=1";
mount(bookingEditor);
assert.equal(sent.length,1);
console.log("CommentDraft and BookingEditor assertions passed");

```

## Целевые тесты проекта

Сначала два отдельных запуска из ТЗ, затем пять выборок. Использовать после тех же проверок окружения.

```bash
source /tmp/hn-env.sh && mix test --max-cases 1 test/scheduling/concurrency_test.exs
source /tmp/hn-env.sh && mix test --max-cases 1 test/payments/concurrency_test.exs
source /tmp/hn-env.sh && mix test --max-cases 1 test/foundation/journal_live_test.exs:14:258:338:715:808:852 test/scheduling/bookings_test.exs:87:109:243 test/foundation/day_overview_live_test.exs:18:197 test/foundation/organization_storage_test.exs:135
source /tmp/hn-env.sh && mix test --max-cases 1 test/scheduling/availability_test.exs:205 test/foundation/organization_storage_test.exs:99:179:309:356:390 test/foundation/operations_workplace_test.exs:459 test/channels/channels_test.exs:363:399:466:590:628 test/channels/email_challenges_test.exs:155:194 test/channels/email_concurrency_test.exs:84 test/growth/crm_test.exs:19 test/growth/analytics_test.exs:30:140
source /tmp/hn-env.sh && mix test --max-cases 1 test/payments/payments_test.exs:75:280:352:443:583:621:731:847 test/growth/reports_exchange_test.exs:112 test/growth/report_cards_test.exs:156:451 test/foundation/organization_provisioning_test.exs:124 test/foundation/permanent_address_card_live_test.exs:66 test/foundation/platform_integrations_test.exs:211 test/foundation/dns_verifier_test.exs
source /tmp/hn-env.sh && mix test --max-cases 1 test/growth/report_cards_test.exs:15 test/foundation/operations_workplace_test.exs:313:381:405 test/scheduling/bookings_test.exs:10
source /tmp/hn-env.sh && mix test --max-cases 1 test/channels/email_identity_test.exs:47 test/channels/email_challenges_test.exs:53
```
