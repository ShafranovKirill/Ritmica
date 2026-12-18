defmodule Ritmica.Scheduling.SaveJournalEntry do
  @moduledoc false
  alias Ritmica.{Customers, Repo}
  alias Ritmica.Scheduling.{BookingEditor, BookingReservations, BookingSeries}

  def run(ctx, input, key, req, form, revision, reservation) do
    Repo.transaction(fn ->
      result =
        Customers.with_entry_customer(
          ctx.actor,
          ctx.organization.id,
          ctx.branch.id,
          input,
          key,
          fn id ->
            write_booking(ctx, key, id, req, form, revision, reservation)
          end
        )

      case result do
        {:ok, [id | _]} -> id
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp write_booking(ctx, key, customer, req, form, revision, reservation) do
    org = ctx.organization.id

    with {:ok, [base | repeats]} <- BookingSeries.requests(ctx.branch, req, form) do
      cond do
        ctx.visit || reservation ->
          with {:ok, [id]} <- save_base(ctx, key, customer, base, revision, reservation),
               {:ok, _} <- save_repeats(ctx, key, customer, repeats),
               do: {:ok, [id]}

        true ->
          BookingEditor.create(ctx.actor, org, key, customer, [base | repeats])
      end
    end
  end

  defp save_base(ctx, key, customer, req, revision, reservation) do
    cond do
      ctx.visit ->
        BookingEditor.update(
          ctx.actor,
          ctx.organization.id,
          key,
          ctx.visit.id,
          revision,
          customer,
          req
        )

      reservation ->
        BookingReservations.convert(
          ctx.actor,
          ctx.organization.id,
          ctx.branch.id,
          reservation,
          key,
          customer,
          req
        )

      true ->
        BookingEditor.create(ctx.actor, ctx.organization.id, key, customer, [req])
    end
  end

  defp save_repeats(_, _, _, []), do: {:ok, []}

  defp save_repeats(ctx, key, customer, repeats),
    do: BookingEditor.create(ctx.actor, ctx.organization.id, key <> "-repeats", customer, repeats)
end
