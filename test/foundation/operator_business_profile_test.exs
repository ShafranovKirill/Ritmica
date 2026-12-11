defmodule Ritmica.OperatorBusinessProfileTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.WorkplaceFixtures, only: [work_conn: 3, capture_workplace_mail: 0]
  alias Ritmica.Organizations.OwnerSetup
  @endpoint RitmicaWeb.Endpoint
  setup do: capture_workplace_mail()

  for mode <- ["master", "pro"] do
    @mode mode
    test "operator provisions, completes and reopens #{@mode} business settings" do
      op = operator()
      conn = work_conn(op, "platform@example.test", "operator")
      {:ok, view, _} = live(conn, "/operator?owner_setup=1")

      {:error, {:live_redirect, %{to: path}}} =
        view
        |> form("#provision-owner", %{
          mode: @mode,
          owner_name: "Анна",
          name: "Студия",
          email: "studio@example.test",
          password: "example-password-for-test"
        })
        |> render_submit()

      {:ok, editor, _} = live(conn, path)

      attrs = %{
        "owner_kind" => "legal_entity",
        "tax_id" => "0123456789",
        "name" => "Студия",
        "director_last_name" => "Де Соуза",
        "director_first_name" => "Анна Мария",
        "director_patronymic" => ""
      }

      assert form(editor, "#operator-business-profile", Map.put(attrs, "tax_id", ""))
             |> render_submit() =~ "Заполните поле"

      assert form(editor, "#operator-business-profile", attrs) |> render_submit() =~
               "Сохранить профиль"

      assert has_element?(editor, "h2", "Дальнейшая настройка")

      org =
        path
        |> String.split("/")
        |> List.last()
        |> String.split("?")
        |> hd()
        |> String.to_integer()

      p = Repo.get!(OwnerSetup, org)
      assert p.director == "Де Соуза Анна Мария"
      {:ok, reopened, _} = live(conn, path)
      assert has_element?(reopened, "[name=director_last_name][value='Де Соуза']")
      assert has_element?(reopened, "[name=director_first_name][value='Анна Мария']")
      assert is_nil(p.director_patronymic)
      assert p.setup_step == :complete
      assert p.tax_id == "0123456789"
      refute has_element?(editor, "#operator-business-profile [name=mode]")

      assert {:error, :forbidden} =
               OwnerSetup.operator_save(account().id, org, p.setup_revision, attrs)

      assert {:error, {:stale, _}} = OwnerSetup.operator_save(op.id, org, 1, attrs)
      assert {:ok, branches} = Ritmica.Organizations.branches_for_operator(op.id, org)

      if @mode == "master" do
        assert length(branches) == 1

        form(editor, "#operator-business-profile", Map.put(attrs, "time_zone", "Asia/Omsk"))
        |> render_submit()

        assert {:ok, [%{time_zone: "Asia/Omsk"}]} =
                 Ritmica.Organizations.branches_for_operator(op.id, org)
      else
        assert branches == []
      end

      {:ok, overview, _} = live(conn, "/operator/organizations/#{org}")
      assert render(overview) =~ "0123456789"
      assert render(overview) =~ "Анна"
    end
  end
end
