defmodule Ritmica.Scheduling do
  @moduledoc "Branch schedules, group sessions and public or staff availability."
  alias Ritmica.{Access, Repo}

  defdelegate filtered_schedule(actor, org, branch, filters, pro?),
    to: Ritmica.Scheduling.WorkSchedule

  defdelegate work_schedule(actor, org, branch_id), to: Ritmica.Scheduling.WorkSchedule

  defdelegate work_schedule_contact_matches(actor, org, branch_id, search),
    to: Ritmica.Scheduling.WorkSchedule

  defdelegate list_rules(actor, org, branch_id, performer_id), to: Ritmica.Scheduling.Workdays

  defdelegate save_rule(actor, org, branch_id, performer_id, attrs, id \\ nil),
    to: Ritmica.Scheduling.Workdays

  defdelegate delete_rule(actor, org, branch_id, performer_id, id),
    to: Ritmica.Scheduling.Workdays

  defdelegate change_workdays(actor, org, branch, performer, operation, days, shifts, breaks),
    to: Ritmica.Scheduling.Workdays

  defdelegate apply_workday_plan(actor, org, branch, performer, changes, shifts, breaks, opts),
    to: Ritmica.Scheduling.Workdays

  defdelegate apply_workday_plans(
                actor,
                org,
                branch,
                expected_by_performer,
                changes,
                shifts,
                breaks,
                opts
              ),
              to: Ritmica.Scheduling.Workdays

  defdelegate planned_workday?(branch, rules, day), to: Ritmica.Scheduling.Workdays

  defdelegate set_online_hours(actor, org, branch, performer, day, minutes, range \\ {0, 1440}),
    to: Ritmica.Scheduling.Workdays

  defdelegate add_workdays(actor, org, branch, performer, days, starts, ends),
    to: Ritmica.Scheduling.Workdays

  defdelegate add_break(actor, org, branch_id, performer, day, starts, ends, key),
    to: Ritmica.Scheduling.Workdays

  defdelegate cancel_break(actor, org, branch_id, performer, day, interval),
    to: Ritmica.Scheduling.Workdays

  defdelegate availability(actor, org, branch_id, service_id, day, performer \\ :any),
    to: Ritmica.Scheduling.Availability

  defdelegate reschedule_availability(actor, org, branch_id, booking_id, day, performer),
    to: Ritmica.Scheduling.Availability

  @type day_result :: %{
          slots: [
            %{
              required(:performer_id) => pos_integer(),
              required(:starts_at) => DateTime.t(),
              optional(atom()) => term()
            }
          ],
          sessions: [
            %{
              required(:session_id) => pos_integer(),
              required(:remaining) => integer(),
              optional(atom()) => term()
            }
          ]
        }
  @type public_error ::
          :not_found | :block_disabled | :unsupported_organization_schema | :invalid_selection
  @type day_reply :: {:ok, day_result()} | {:error, public_error()}
  @type person_filter :: :any | pos_integer()

  @doc """
  Reads one location-local day in the public company scope, without reserving it.
  The caller checks publication and form restrictions. Classic omits sessions.
  Outside the booking horizon both lists are empty. A repeat reads current facts.
  """
  @spec public_availability(String.t(), pos_integer(), pos_integer(), Date.t()) :: day_reply()
  @spec public_availability(String.t(), pos_integer(), pos_integer(), Date.t(), person_filter()) ::
          day_reply()
  @spec public_availability(
          String.t(),
          pos_integer(),
          pos_integer(),
          Date.t(),
          person_filter(),
          :public | :classic
        ) :: day_reply()
  defdelegate public_availability(
                slug,
                branch_id,
                service_id,
                day,
                performer \\ :any,
                scope \\ :public
              ),
              to: Ritmica.Scheduling.Availability

  defdelegate form_day(org, branch, service, day, performer, scope, allow, channel),
    to: Ritmica.Scheduling.Availability

  defdelegate preview_availability(org, branch, service, day, performer),
    to: Ritmica.Scheduling.Availability

  defdelegate create_series(actor, org, branch_id, service_id, attrs),
    to: Ritmica.Scheduling.SeriesCommands

  defdelegate create_work_schedule_session(actor, org, branch_id, service_id, name, spec),
    to: Ritmica.Scheduling.SeriesCommands

  defdelegate change_group_series(actor, org, branch_id, id, expected, operation, kind \\ :group),
    to: Ritmica.Scheduling.SeriesCommands

  defdelegate group_series_breaks(id), to: Ritmica.Scheduling.SeriesCommands

  defdelegate group_series_revision(series, sessions, breaks),
    to: Ritmica.Scheduling.SeriesCommands

  defdelegate group_series_protection(series, sessions, breaks),
    to: Ritmica.Scheduling.SeriesCommands

  defdelegate link_group_breaks(actor, branch, series, attrs, key),
    to: Ritmica.Scheduling.SeriesCommands

  defdelegate add_sessions(actor, org, series_id, specs), to: Ritmica.Scheduling.SeriesCommands

  defdelegate replace_trainer(actor, org, series_id, selection, performer_id),
    to: Ritmica.Scheduling.SeriesCommands

  defdelegate note_target(member, kind, id), to: Ritmica.Scheduling.SeriesCommands
  defdelegate valid_session_spec?(spec), to: Ritmica.Scheduling.SeriesCommands

  defdelegate session_time_available?(branch, session, start, span, allow_extension),
    to: Ritmica.Scheduling.SeriesCommands

  defdelegate fits?(branch, performer_id, span, service_id, start),
    to: Ritmica.Scheduling.SeriesCommands

  defdelegate fits?(branch, performer_id, span), to: Ritmica.Scheduling.SeriesCommands

  def space_calendar(actor, org, branch, day, mode) do
    alias Ritmica.{OrganizationStorage, Spaces}

    Ritmica.Access.for_account(actor, org, :journal, fn context, member ->
      with {:ok, _} <-
             Access.branch(member, branch.id, prefix: OrganizationStorage.prefix(context)) do
        Repo.with_organization(context, fn ->
          {left, right} = Ritmica.Scheduling.Calendar.bounds(day, branch)
          spaces = Spaces.settings(org, branch.id, availability: true, include_archived: true)

          spans =
            if mode, do: Spaces.reservations(org, [branch.id], left, right), else: []

          {:ok, %{spaces: spaces, spans: spans, left: left, right: right}}
        end)
      end
    end)
  end

  alias Ritmica.Scheduling.SessionCommands

  defdelegate save_work_entry(context, customer, service, spec, payment),
    to: SessionCommands,
    as: :save_with_customer

  defdelegate save_group_schedule(context, service, attrs),
    to: SessionCommands,
    as: :save_schedule_with_customers

  defdelegate book_participant(actor, org, kind, key, request, input), to: SessionCommands
  defdelegate cancel_participant(actor, org, kind, id, rev, reason), to: SessionCommands
  defdelegate participant_attendance(actor, org, kind, id, rev, attendance), to: SessionCommands
  defdelegate preview_cancellation(actor, org, kind, id, reason), to: SessionCommands
  defdelegate confirm_cancellation(actor, org, kind, id, digest, proof), to: SessionCommands

  defdelegate confirm_move(actor, org, move), to: Ritmica.Scheduling.ConfirmMove, as: :confirm

  defdelegate display_status(booking), to: Ritmica.VisitFacts

  defdelegate group_attendance(booking, session),
    to: Ritmica.Scheduling.AttendanceSheet,
    as: :result

  defdelegate correct_attendance(actor, org, session, booking, revision, attendance, reason),
    to: Ritmica.Scheduling.AttendanceSheet,
    as: :correct

  defdelegate confirm_group_copy(actor, org, branch, rows, range, weekdays, revision, key),
    to: Ritmica.Scheduling.GroupScheduleCopy,
    as: :confirm

  defdelegate preview_group_copy(actor, org, branch, rows, range, weekdays),
    to: Ritmica.Scheduling.GroupScheduleCopy,
    as: :preview

  defdelegate change_session(actor, org, branch, id, start, capacity, expected, kind, edits),
    to: Ritmica.Scheduling.Groups,
    as: :change_session

  defdelegate change_session_spaces(actor, org, branch, series, kind, selections, key),
    to: Ritmica.Scheduling.Groups,
    as: :change_spaces

  defdelegate set_public_booking_mode(actor, org, branch, session, mode, kind),
    to: Ritmica.Scheduling.Groups,
    as: :set_public_booking_mode

  defdelegate create_group(actor, org, branch, service, attrs, key),
    to: Ritmica.Scheduling.Groups,
    as: :create

  defdelegate delete_group(actor, org, branch, series, revision, key, kind),
    to: Ritmica.Scheduling.Groups,
    as: :delete

  defdelegate add_group_dates(actor, org, series, specs, key),
    to: Ritmica.Scheduling.Groups,
    as: :add

  defdelegate replace_group_trainer(actor, org, series, selection, trainer),
    to: Ritmica.Scheduling.Groups,
    as: :replace

  defdelegate groups(actor, org, branch, day, space, request),
    to: Ritmica.Scheduling.Groups,
    as: :list

  defdelegate upcoming_groups(actor, org, branch, day, now),
    to: Ritmica.Scheduling.Groups,
    as: :upcoming

  defdelegate group_schedules(actor, org, branch, filters, kind, request),
    to: Ritmica.Scheduling.Groups,
    as: :schedules

  defdelegate schedule_trainers(actor, org, branch, kind),
    to: Ritmica.Scheduling.Groups,
    as: :schedule_trainers

  defdelegate group_series(actor, org, branch, id, kind),
    to: Ritmica.Scheduling.Groups,
    as: :series

  defdelegate session(actor, org, branch, id, kind), to: Ritmica.Scheduling.Groups, as: :session
  defdelegate session(actor, org, branch, id), to: Ritmica.Scheduling.Groups, as: :session

  defdelegate preview_session(actor, org, branch, id, capacity, start, finish, space, kind),
    to: Ritmica.Scheduling.Groups,
    as: :preview_session

  defdelegate preview_group_spaces(actor, org, branch, kind, service, specs, excluded),
    to: Ritmica.Scheduling.Groups,
    as: :preview_spaces

  defdelegate preview_existing_spaces(actor, org, branch, kind, sessions),
    to: Ritmica.Scheduling.Groups,
    as: :preview_existing_spaces

  defdelegate apply_windows(actor, org, branch, items, expected, key),
    to: Ritmica.Scheduling.Windows,
    as: :apply

  defdelegate remove_window(actor, org, branch, id, revision),
    to: Ritmica.Scheduling.Windows,
    as: :remove

  defdelegate windows(actor, org, branch, dates, ids, permission),
    to: Ritmica.Scheduling.Windows,
    as: :list

  defdelegate windows(actor, org, branch, dates, ids), to: Ritmica.Scheduling.Windows, as: :list

  defdelegate preview_windows(actor, org, branch, items),
    to: Ritmica.Scheduling.Windows,
    as: :preview

  defdelegate schedule_impact(actor, org, branch, person, days),
    to: Ritmica.Scheduling.Windows,
    as: :schedule_impact

  defdelegate following_windows(actor, org, branch, id),
    to: Ritmica.Scheduling.Windows,
    as: :following

  defdelegate window_offers(actor, org, branch, person),
    to: Ritmica.Scheduling.Windows,
    as: :offers

  defdelegate journal_services(actor, org, branch),
    to: Ritmica.Scheduling.Windows,
    as: :journal_services

  defdelegate branch_day(actor, org, branch, block, now),
    to: Ritmica.Scheduling.BranchDay,
    as: :read

  defdelegate work_schedule_facts(actor, org, branch, ids, days),
    to: Ritmica.Scheduling.WorkScheduleFacts,
    as: :list

  defdelegate journal_card(member, blocks, id, details), to: Ritmica.Scheduling.Visit

  defdelegate journal_period(member, blocks, branch, day, view, request),
    to: Ritmica.Scheduling.Journal,
    as: :period

  defdelegate journal(actor, org, branch, day, view, filters),
    to: Ritmica.Scheduling.Journal,
    as: :list

  defdelegate payment_filter_available?(actor, org),
    to: Ritmica.Scheduling.Journal,
    as: :payment_filter_available?

  defdelegate booking_due(actor, org, id), to: Ritmica.Scheduling.Journal, as: :booking_due

  defdelegate journal_performers(actor, org, branch, scope),
    to: Ritmica.Scheduling.Journal,
    as: :performers

  defdelegate journal_performers(actor, org, branch),
    to: Ritmica.Scheduling.Journal,
    as: :performers

  defdelegate free_windows(actor, org, branch, day, days, filters),
    to: Ritmica.Scheduling.Journal,
    as: :free_windows

  defdelegate journal_sessions(actor, org, branch, day, view, filters),
    to: Ritmica.Scheduling.Journal,
    as: :sessions

  defdelegate journal_sessions(actor, org, branch, day, view),
    to: Ritmica.Scheduling.Journal,
    as: :sessions

  defdelegate customer_visits(actor, org, customer, before_id),
    to: Ritmica.Scheduling.Journal,
    as: :customer_visits

  defdelegate booking_history(actor, org, booking, request),
    to: Ritmica.Scheduling.Journal,
    as: :booking_history

  defdelegate editor_history(actor, org, booking, request),
    to: Ritmica.Scheduling.Journal,
    as: :editor_history

  defdelegate online_hours(branch, performer, day), to: Ritmica.Scheduling.OnlineHours, as: :get
  defdelegate public_organization(slug), to: Ritmica.Scheduling.Scope

  @doc "Initialize the immutable schedule mode version during trusted company setup."
  @spec initialize_schedule(pos_integer()) :: {:ok, :initialized} | {:error, term()}
  def initialize_schedule(org) do
    Ritmica.OrganizationStorage.run(org, fn ->
      Ritmica.Repo.insert_all(Ritmica.Scheduling.AvailabilityScope, [%{organization_id: org}],
        on_conflict: :nothing
      )

      {:ok, :initialized}
    end)
  end

  defdelegate invalidate_branch(branch), to: Ritmica.Scheduling.Projection

  defdelegate setup_step(org, mode), to: Ritmica.Scheduling.WorkSchedule

  defdelegate setup_availability(actor, org, branch, now \\ DateTime.utc_now()),
    to: Ritmica.Scheduling.SetupAvailability,
    as: :read
end
