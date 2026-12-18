defmodule Ritmica.Publication.BookingFlowTest do
  use ExUnit.Case, async: true
  alias Ritmica.Publication.BookingFlow

  test "selection needs an online session and a current matching offer" do
    request = %{"session_id" => 7}
    session = %{branch_id: 1, service_id: 2, performer_id: 3}
    offers = [%{branch: %{id: 1}, service: %{id: 2}, performer: %{id: 3}}]
    assert :ok = BookingFlow.check(offers, request, session)
    assert {:error, :invalid_preselection} = BookingFlow.check(offers, request, nil)
    assert {:error, :invalid_preselection} = BookingFlow.check([], request, session)
  end

  test "a targeted offer needs a token and a required pass takes precedence" do
    form = %{
      "form_type" => "custom",
      "target_key" => "intro",
      "conditional" => %{"pass_mode" => "required"}
    }

    items = [%{performer_id: 8, offer_token: nil}]
    assert {:error, :pass_required} = BookingFlow.booking_type(form, items, nil, false)
    assert {:error, :offer_changed} = BookingFlow.booking_type(form, items, 7, false)
  end
end
