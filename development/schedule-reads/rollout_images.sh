#!/usr/bin/env bash
set -euo pipefail
export MIX_ENV=test POSTGRES_HOST=127.0.0.1 POSTGRES_DB=ritmica_test
[[ $POSTGRES_PORT =~ ^[0-9]+$ && $POSTGRES_PORT != 5432 ]]
export DATABASE_URL="ecto://postgres:${POSTGRES_PASSWORD}@127.0.0.1:${POSTGRES_PORT}/ritmica_test"
release_eval() {
  docker run --rm --network host -e DATABASE_URL -e PHX_SERVER=false "ritmica:stage11-$1" eval "
  Application.load(:ritmica)
  Application.put_env(:ritmica,Oban,Keyword.merge(Application.fetch_env!(:ritmica,Oban),testing: :manual, plugins: false, queues: false))
  {:ok,_}=Application.ensure_all_started(:ritmica)
  alias Ritmica.Scheduling.Projection
  alias Ritmica.Reports.Exports
  alias Ritmica.Repo
  $2"
}
for writer in old new; do
  reader=old
  if [[ $writer == old ]]; then reader=new; fi
  read -r org actor row rev date branch person service customer < <(mix run --no-start --no-compile development/schedule-reads/rollout_seed.exs | tail -1)
  release_eval "$writer" "
    {:ok,_}=Exports.queue($actor,$org,3,~D[$date],~D[$date])
    {:ok,_}=Oban.insert(Projection.new(%{version: 1,organization_id: $org,id: $row,revision: $rev}))
    IO.puts(\"$writer queued\")"
  release_eval "$reader" "
    jobs=Repo.all(Oban.Job) |> Enum.filter(&(&1.args[\"organization_id\"] == $org))
    for module <- [Projection,Exports.Worker] do
      job=Enum.find(jobs,&(&1.worker == Oban.Worker.to_string(module) and &1.args[\"action\"] != \"expire\"))
      :ok=module.perform(job)
      :ok=module.perform(job)
    end
    %{projected_revision: $rev}=Repo.get!(Projection,$row)
    %{status: :ready}=Repo.get_by!(Exports,organization_id: $org)
    IO.puts(\"$reader replay ok\")"
done

release_eval new "
  {:ok,1}=Ritmica.Scheduling.AvailabilityScope.rebuild($org,$branch)
  Application.put_env(:ritmica,:availability_rollout,%{$org => %{registration: false, warm: false}})
  nil=Ritmica.Scheduling.AvailabilityRead.policy($org)[:day]"
release_eval old "
  item=%{branch_id: $branch,performer_id: $person,service_id: $service,starts_at: ~U[${date} 10:00:00Z]}
  {:ok,[visit]}=Ritmica.Bookings.book($actor,$org,\"rollback-visit\",$customer,[item])
  {:ok,[^visit]}=Ritmica.Bookings.book($actor,$org,\"rollback-visit\",$customer,[item])
  {:ok,payment}=Ritmica.Payments.charge($actor,$org,\"rollback-cash\",[visit],:cash)
  {:ok,^payment}=Ritmica.Payments.charge($actor,$org,\"rollback-cash\",[visit],:cash)"
release_eval new "
  alias Ritmica.Scheduling.{AvailabilityRecovery,AvailabilityScope,AvailabilityRead,Scope,Calendar}
  {:ok,1}=AvailabilityRecovery.rotate($org)
  {:ok,_}=Projection.register_day($org,$branch,$person,~D[$date])
  {:ok,1}=AvailabilityScope.rebuild($org,$branch)
  {:ok,b}=Scope.branch(:system,$org,$branch)
  :pro=b.schedule_mode
  range=Date.range(~D[$date],~D[$date])
  Application.put_env(:ritmica,:availability_rollout,%{$org => %{day: :pilot}})
  expected=Calendar.period_windows(b,[$person],range,0)
  ^expected=AvailabilityRead.period(b,[$person],range,:day)
  [_]=Repo.all_by(Ritmica.Scheduling.Booking,organization_id: $org)
  [_]=Repo.all_by(Ritmica.Payments.CashEntry,organization_id: $org)
  IO.puts(\"rollback facts ok\")"
