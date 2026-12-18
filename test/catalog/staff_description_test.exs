defmodule Ritmica.StaffDescriptionTest do
  use ExUnit.Case, async: true
  alias Ritmica.Catalog.Performer
  alias RitmicaWeb.StaffDescription

  test "legacy text and formatted text are escaped, only safe links survive" do
    assert StaffDescription.html("<test>\nNext") == "&lt;test&gt;<br>Next"

    text = fn url ->
      %{
        type: "text",
        text: "<hello>",
        marks: [%{type: "bold"}, %{type: "link", attrs: %{href: url}}]
      }
    end

    doc = %{
      type: "doc",
      content: [
        %{
          type: "paragraph",
          content: [text.("javascript:alert(1)"), text.("https://example.test/")]
        }
      ]
    }

    html = StaffDescription.html("tiptap:" <> Jason.encode!(doc))
    assert html =~ "<strong>&lt;hello&gt;</strong>"
    assert html =~ ~s(href="https://example.test/")
    refute html =~ "javascript"
    refute html =~ "<hello>"
  end

  test "large biographies report a field validation error" do
    changes =
      Performer.changeset(%Performer{}, %{
        name: "Алина",
        public_description: String.duplicate("я", 40_001)
      })

    assert changes.errors[:public_description]
  end
end
