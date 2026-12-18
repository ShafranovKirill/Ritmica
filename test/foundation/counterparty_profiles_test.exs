defmodule Ritmica.CounterpartyProfilesTest do
  use Ritmica.DataCase, async: false

  alias Ritmica.Counterparties
  alias Ritmica.Identity.Membership

  test "directory filters by name, formatted phone and active owner before pagination" do
    op = operator()

    for n <- 1..31 do
      insert_party("А Контрагент #{n}", %{owner_kind: "individual"})
    end

    party =
      insert_party("Яна", %{
        owner_kind: "sole_trader",
        director_last_name: "Орлова",
        director_first_name: "Яна",
        director_patronymic: "Ивановна",
        phone: "8 (999) 555-10-12",
        settlement_account: String.duplicate("0", 20)
      })

    active = business(op, "linked-owner", party)
    other = business(op, "other-owner")

    unassigned =
      insert_party("Неназначенный", %{
        owner_kind: "individual",
        phone: "+79995551013"
      })

    Repo.insert!(%Membership{
      account_id: unassigned.id,
      organization_id: other.org.id,
      role: :owner,
      revoked_at: DateTime.utc_now()
    })

    for term <- [
          "яна",
          "Орлова Яна",
          "Яна Орлова",
          "+7 (999) 555-10-12",
          "89995551012",
          "555-10-12"
        ] do
      assert {:ok, %{rows: [row], page: 1}} =
               Counterparties.directory_page(op.id, 1, %{"q" => term})

      assert row.id == party.id

      assert row.organizations == [
               %{account_id: party.id, id: active.org.id, name: active.org.name}
             ]

      assert row.profile.settlement_account == nil
    end

    assert {:ok, %{rows: [%{id: id}]}} =
             Counterparties.directory_page(op.id, 1, %{"q" => "8(999)5551013"})

    assert id == unassigned.id

    assert {:ok, %{rows: [%{id: id}]}} =
             Counterparties.directory_page(op.id, 1, %{
               "organization" => Integer.to_string(active.org.id)
             })

    assert id == party.id

    assert {:ok, %{rows: [%{id: id}]}} =
             Counterparties.directory_page(op.id, 1, %{
               "organization" => "unassigned",
               "q" => "неназначенный"
             })

    assert id == unassigned.id

    assert {:ok, %{rows: []}} =
             Counterparties.directory_page(op.id, 1, %{
               "organization" => "unassigned",
               "q" => "Яна"
             })

    assert {:ok, options} = Counterparties.organization_options(op.id)
    assert %{id: active.org.id, name: active.org.name} in options
    assert %{id: other.org.id, name: other.org.name} in options
    assert {:error, :forbidden} = Counterparties.directory_page(party.id, 1, %{})
    assert {:error, :forbidden} = Counterparties.organization_options(party.id)
  end

  test "legal names participate in search only for company and entrepreneur profiles" do
    op = operator()

    entrepreneur =
      insert_party("Иванова", %{
        owner_kind: "sole_trader",
        legal_name: "ИП Северное сияние",
        tax_id: "770000000001"
      })

    company =
      insert_party("Петров", %{
        owner_kind: "legal_entity",
        legal_name: "ООО Северное сияние",
        tax_id: "7700000001"
      })

    filters = %{"q" => "Северное сияние"}
    assert {:ok, %{rows: rows}} = Counterparties.directory_page(op.id, 1, filters)
    assert MapSet.new(rows, & &1.id) == MapSet.new([entrepreneur.id, company.id])

    assert {:ok, profile} =
             Counterparties.update(op.id, entrepreneur.id, %{"owner_kind" => "individual"})

    assert profile.legal_name == "ИП Северное сияние"
    assert {:ok, %{rows: [%{id: id}]}} = Counterparties.directory_page(op.id, 1, filters)
    assert id == company.id

    assert {:ok, _} =
             Counterparties.update(op.id, entrepreneur.id, %{"owner_kind" => "self_employed"})

    assert {:ok, %{rows: [%{id: id}]}} = Counterparties.directory_page(op.id, 1, filters)
    assert id == company.id
  end

  test "an individual entrepreneur can save separate registration, tax and bank details" do
    op = operator()
    party = insert_party("Орлова", %{owner_kind: "sole_trader"})

    refute Counterparties.requisites_complete?(Repo.get!(Counterparties, party.id))

    attrs = %{
      "director_first_name" => "Яна",
      "director_last_name" => "Орлова",
      "legal_name" => "ИП Яна Орлова",
      "tax_id" => "770000000001",
      "ogrnip" => "300000000000001",
      "registration_address" => "г. Москва",
      "tax_regime" => "professional_income",
      "bank_name" => "Демо Банк",
      "bank_bik" => "000000001",
      "settlement_account" => String.duplicate("0", 20),
      "correspondent_account" => String.duplicate("1", 20)
    }

    assert {:ok, profile} = Counterparties.update(op.id, party.id, attrs)
    assert profile.country == "Россия"
    assert profile.vat_mode == "no_vat"
    assert Counterparties.requisites_complete?(profile)

    assert {:ok, %{profile: stored}} = Counterparties.lookup(op.id, party.id)
    assert stored.ogrnip == attrs["ogrnip"]
    assert stored.settlement_account == attrs["settlement_account"]
    assert stored.correspondent_account == attrs["correspondent_account"]

    assert {:error, %Ecto.Changeset{errors: errors}} =
             Counterparties.update(op.id, party.id, %{
               "name" => "Не сохранится",
               "ogrnip" => "123",
               "bank_bik" => "x",
               "settlement_account" => "123"
             })

    assert Keyword.has_key?(errors, :ogrnip)
    assert Keyword.has_key?(errors, :bank_bik)
    assert Keyword.has_key?(errors, :settlement_account)
    assert {:ok, %{name: "Орлова"}} = Counterparties.lookup(op.id, party.id)
  end

  test "changing legal status validates existing tax numbers and incompatible tax regimes" do
    op = operator()

    party =
      insert_party("Волкова", %{
        owner_kind: "sole_trader",
        tax_id: "770000000001",
        legal_name: "ИП Волкова",
        tax_regime: "patent",
        vat_mode: "no_vat"
      })

    assert {:error, %Ecto.Changeset{errors: errors}} =
             Counterparties.update(op.id, party.id, %{"owner_kind" => "legal_entity"})

    assert Keyword.has_key?(errors, :tax_id)

    assert {:ok, profile} =
             Counterparties.update(op.id, party.id, %{
               "owner_kind" => "legal_entity",
               "tax_id" => "7700000001",
               "legal_name" => "ООО Студия"
             })

    assert profile.tax_regime == nil
    refute Counterparties.requisites_complete?(profile)

    for regime <- ["patent", "professional_income"] do
      assert {:error, %Ecto.Changeset{errors: errors}} =
               Counterparties.update(op.id, party.id, %{"tax_regime" => regime})

      assert Keyword.has_key?(errors, :tax_regime)
    end

    assert {:error, %Ecto.Changeset{errors: errors}} =
             Counterparties.update(op.id, party.id, %{"owner_kind" => "sole_trader"})

    assert Keyword.has_key?(errors, :tax_id)

    assert {:ok, self_employed} =
             Counterparties.update(op.id, party.id, %{
               "owner_kind" => "self_employed",
               "tax_id" => "770000000002"
             })

    assert self_employed.tax_regime == "professional_income"
    assert self_employed.vat_mode == "no_vat"

    assert {:error, %Ecto.Changeset{errors: errors}} =
             Counterparties.update(op.id, party.id, %{"tax_regime" => "simplified"})

    assert Keyword.has_key?(errors, :tax_regime)
  end

  test "legacy incomplete profiles can still edit contact details" do
    op = operator()
    party = insert_party("Старый профиль", %{owner_kind: "legal_entity", country: nil})

    assert {:ok, updated} =
             Counterparties.update(op.id, party.id, %{"phone" => "+79995550001"})

    assert updated.country == "Россия"
    assert updated.phone == "+79995550001"
    refute Counterparties.requisites_complete?(updated)

    party = insert_party("Без статуса", %{owner_kind: nil})

    assert {:ok, updated} =
             Counterparties.update(op.id, party.id, %{"phone" => "+79995550002"})

    assert updated.phone == "+79995550002"
    refute Counterparties.requisites_complete?(updated)
  end

  defp insert_party(name, attrs) do
    account = account(name)
    Repo.insert!(struct!(Counterparties, Map.put(attrs, :account_id, account.id)))
    account
  end
end
