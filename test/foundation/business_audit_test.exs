defmodule Ritmica.BusinessAuditTest do
  use Ritmica.DataCase, async: true
  alias Ritmica.{Audit, BranchPanel, CalendarFeed, Organizations}

  test "every table has transactional capture, an explicit event writer, or a technical purpose" do
    explicit =
      ~w(counterparties journal_windows booking_media platform_integrations booking_events
        branch_spaces branch_space_services branch_space_closures)

    # Each refresh rebuilds segment_members from the audited customer_segments criteria.
    # media_assets tracks storage and processing; publishing a photo changes the audited performer.
    # availability_scopes holds revisions and rebuild cursors for derived availability.
    # branch_map_previews caches generated images for the audited branch coordinates.
    technical =
      ~w(analytics_deliveries audit_events availability_days availability_scopes booking_attributions
      booking_commands booking_funnel_events branch_map_previews campaign_recipients client_attempts client_email_changes
      client_flows email_audit_events email_challenge_failures email_challenges email_contact_drafts
      email_delivery_transitions media_assets notification_deliveries oban_jobs oban_peers payment_inbox
      report_exports report_nightly_facts performer_occupancies public_catalog_revisions schema_migrations
      segment_members shift_cancellation_items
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

  test "personal preferences are scoped, capture applied values only, and ignore replays" do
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
             "favorites" => %{"after" => ["journal", "reports"]}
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
    assert row.changes["name"] == %{"after" => "East"}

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

  test "entity history isolates type, key and organization and pages tied timestamps in both directions" do
    s = business(operator(), "history-query")
    other = business(operator(), "history-foreign")
    date = DateTime.utc_now()

    event = %{
      organization_id: s.org.id,
      actor_id: s.owner.id,
      branch_id: s.branch.id,
      subject_type: "class_session",
      subject_id: 777,
      action: "class_session.changed",
      inserted_at: date,
      changes: %{"capacity" => %{"before" => 6, "after" => 9}}
    }

    Repo.insert_all(
      Audit,
      List.duplicate(event, 51) ++
        [
          %{event | subject_type: "class_series", action: "class_series.updated"},
          %{event | subject_id: 778}
        ]
    )

    assert {:ok, _} =
             Audit.record(s.owner.id, s.org.id, "custom.changed", "777", s.branch.id, "custom")

    assert {:ok, %{rows: [%{subject_key: "777"}]}} =
             Audit.history(s.owner.id, s.org.id, "custom", {:key, "777"})

    assert {:error, :invalid_subject} = Audit.history(s.owner.id, s.org.id, "class_session", nil)
    assert {:error, _} = Audit.history(other.owner.id, s.org.id, "class_session", 777)
    assert {:ok, %{rows: []}} = Audit.history(other.owner.id, other.org.id, "class_session", 777)

    for sort <- [:oldest, :newest] do
      filters = %{sort: sort, actor: s.owner.id, branch: s.branch.id}

      assert {:ok, %{rows: rows, next: cursor}} =
               Audit.history(s.owner.id, s.org.id, "class_session", 777, filters)

      assert length(rows) == 50

      assert {:ok, %{rows: [last], next: nil}} =
               Audit.history(s.owner.id, s.org.id, "class_session", 777, filters, cursor)

      ids = Enum.map(rows ++ [last], & &1.id)
      assert length(Enum.uniq(ids)) == 51
      assert ids == Enum.sort(ids, if(sort == :oldest, do: :asc, else: :desc))

      assert Enum.all?(
               rows ++ [last],
               &(&1.subject == 777 and &1.changes == event.changes and
                   &1.subject_type == "class_session")
             )
    end
  end

  test "registry indexes keyed events and separates logged actions from changes" do
    s = business(operator(), "audit-filter-values")

    for action <- ~w(custom.created custom.changed custom.deleted) do
      assert {:ok, _} = Audit.record(s.owner.id, s.org.id, action, "ref", s.branch.id, "custom")
    end

    assert {:ok, _} = Audit.record(s.owner.id, s.org.id, "workplace.staff_login")

    for {operation, action} <- [
          {"insert", "custom.created"},
          {"update", "custom.changed"},
          {"delete", "custom.deleted"}
        ] do
      assert {:ok, page} =
               Audit.registry(
                 s.owner.id,
                 s.org.id,
                 %{subject_type: "custom", actor: s.owner.id, operation: operation},
                 nil,
                 0
               )

      assert page.options.subjects == [{"custom", nil, "ref"}]
      assert [%{action: ^action, operation: ^operation}] = page.rows
    end

    assert {:ok, %{rows: [%{operation: nil} | _]}} =
             Audit.overview(s.owner.id, s.org.id, %{action: "workplace.staff_login"}, nil)
  end

  test "object picker limits choices, keeps a selected item and excludes unknown IDs" do
    s = business(operator(), "audit-choices")
    now = DateTime.utc_now()

    Repo.insert_all(
      Audit,
      for id <- 1..101 do
        %{
          organization_id: s.org.id,
          actor_id: s.owner.id,
          subject_type: "class_session",
          subject_id: id,
          action: "class_session.changed",
          inserted_at: now
        }
      end
    )

    filters = %{subject_type: "class_session"}
    assert {:ok, %{options: first}} = Audit.registry(s.owner.id, s.org.id, filters, nil, 0)
    assert length(first.subjects) == 100
    assert first.next == 100
    assert {:ok, %{options: last}} = Audit.registry(s.owner.id, s.org.id, filters, nil, 100)
    assert last.previous == 0
    assert last.subjects == [{"class_session", 1, nil}]

    assert {:ok, %{options: pinned}} =
             Audit.registry(s.owner.id, s.org.id, Map.put(filters, :subject, 1), nil, 0)

    assert {"class_session", 1, nil} in pinned.subjects

    assert {:ok, %{options: missing}} =
             Audit.registry(s.owner.id, s.org.id, Map.put(filters, :subject, 999), nil, 0)

    refute {"class_session", 999, nil} in missing.subjects
  end
end
