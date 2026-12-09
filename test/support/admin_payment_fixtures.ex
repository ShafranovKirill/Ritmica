defmodule Ritmica.AdminPaymentFixtures do
  import ExUnit.Assertions
  import ExUnit.Callbacks, only: [on_exit: 1]
  import Ritmica.SchedulingFixtures

  alias Ritmica.{Bookings, OrganizationStorage, Organizations, Payments, Repo}
  alias Ritmica.Payments.{Attempt, YooKassa}

  @secret_ref "RITMICA_PAYMENT_SECRET_ADMIN_TEST"

  def payment_studio(provider) do
    previous = System.get_env(@secret_ref)
    System.put_env(@secret_ref, "test-shop-key")

    on_exit(fn ->
      if previous, do: System.put_env(@secret_ref, previous), else: System.delete_env(@secret_ref)
    end)

    studio = provisioned_studio("admin-payment")
    assert {:ok, _} = Organizations.set_blocks(studio.operator.id, studio.org.id, [:payments])

    assert {:ok, store} =
             Payments.register_store(studio.operator.id, studio.org.id, %{
               provider: provider,
               account_ref: "441",
               mode: :test,
               secret_ref: @secret_ref
             })

    assert {:ok, _} = Payments.set_store_active(studio.operator.id, studio.org.id, store.id, true)
    trainer = performer(studio)
    shift(studio, trainer)
    {studio, store, trainer}
  end

  def pending_payment(studio, store, trainer, key, time) do
    assert {:ok, [booking_id]} =
             Bookings.book(studio.owner.id, studio.org.id, key, studio.customer.id, [
               selection(studio, moment(studio, time), trainer)
             ])

    assert {:ok, %{payment_reference: reference}} =
             Payments.charge(studio.owner.id, studio.org.id, key, [booking_id], :link, store.id)

    prefix = OrganizationStorage.studio_prefix(studio.org.id)
    {Repo.get_by!(Attempt, [reference: reference], prefix: prefix), booking_id}
  end

  def complete_payment(attempt, store) do
    assert {:ok, %{status: :succeeded} = paid} =
             Payments.settle(attempt, %{
               "id" => "admin-payment-#{attempt.id}",
               "status" => "succeeded",
               "test" => true,
               "amount" => YooKassa.amount(attempt.amount_minor, attempt.currency),
               "recipient" => %{"account_id" => store.account_ref},
               "metadata" => %{"ritmica_attempt" => attempt.reference}
             })

    paid
  end
end
