defmodule Ritmica.BusinessAuditTest do
  use Ritmica.DataCase, async: true
  alias Ritmica.{Audit, BranchPanel, CalendarFeed, Organizations}

  test "every table has transactional capture, an explicit event writer, or a technical purpose" do
    explicit =
      ~w(counterparties journal_windows booking_media platform_integrations booking_events
        branch_spaces branch_space_services branch_space_closures)

    technical = ~w(analytics_deliveries audit_events availability_days booking_attributions
      booking_commands booking_funnel_events campaign_recipients client_attempts client_email_changes
      client_flows email_audit_events email_challenge_failures email_challenges email_contact_drafts
      email_delivery_transitions notification_deliveries oban_jobs oban_peers payment_inbox
      report_exports report_nightly_facts performer_occupancies public_catalog_revisions schema_migrations shift_cancellation_items
      undo_receipts workplace_challenges workplace_sessions)

    %{rows: rows} =
      Repo.query!("""
      SELECT tablename FROM pg_tables t
      WHERE schemaname = current_schema() AND NOT EXISTS (
        SELECT 1 FROM pg_trigger WHERE tgrelid = format('%I.%I', t.schemaname, t.tablename)::regclass
          AND tgname = 'capture_business_change' AND tgenabled <> 'D')
      """)

    assert List.flatten(rows) -- (explicit ++ technical) == []
  end

  test "personal preferences are scoped, capture before and after, and ignore replays" do
    s = business(operator(), "audit-panel")

    save = fn ->
      BranchPanel.update(
        s.owner.id,
        s.org.id,
        s.branch.id,
        ["journal"],
        {:favorite, "reports", true}
      )
    end

    assert {:ok, _} = save.()
    assert {:ok, _} = save.()
    filters = %{subject_type: "branch_panel", subject: s.owner.id}
    assert {:ok, %{rows: [row]}} = Audit.overview(s.owner.id, s.org.id, filters, nil)
    assert row.branch == s.branch.id
    assert row.actor_id == s.owner.id
    assert row.initiator == "staff"

    assert row.changes == %{
             "favorites" => %{"before" => ["journal"], "after" => ["journal", "reports"]}
           }

    other = business(operator(), "other-audit-panel")
    assert {:ok, %{rows: []}} = Audit.overview(other.owner.id, other.org.id, filters, nil)
    assert {:ok, nil} = Audit.detail(other.owner.id, other.org.id, "audit", row.id)
  end

  test "a command enriches its row change and a rollback leaves neither write" do
    s = business(operator(), "audit-branch")

    assert {:ok, _} =
             Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{name: "East"})

    filters = %{subject_type: "branch", subject: s.branch.id, action: "branch.updated"}
    assert {:ok, %{rows: [row]}} = Audit.overview(s.owner.id, s.org.id, filters, nil)
    assert row.changes["name"] == %{"before" => "Main", "after" => "East"}

    assert {:error, :rollback} =
             Repo.transact(fn ->
               {:ok, _} =
                 Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{name: "West"})

               {:error, :rollback}
             end)

    assert {:ok, %{rows: [^row]}} = Audit.overview(s.owner.id, s.org.id, filters, nil)
    assert {:ok, %{name: "East"}} = Organizations.get_branch(s.owner.id, s.org.id, s.branch.id)
  end

  test "deletion keeps the entity ID and excludes subscription tokens" do
    s = business(operator(), "audit-delete")
    assert {:ok, _} = CalendarFeed.issue(s.owner.id, s.org.id)
    assert {:ok, deleted} = CalendarFeed.revoke(s.owner.id, s.org.id)
    assert is_integer(deleted.subject_id)
    filters = %{subject_type: "calendar_link", subject: deleted.subject_id}
    assert {:ok, %{rows: [revoke, issue]}} = Audit.overview(s.owner.id, s.org.id, filters, nil)
    assert [revoke.action, issue.action] == ["calendar_link.revoked", "calendar_link.issued"]
    refute Map.has_key?(revoke.changes, "token_hash")
  end
end
