defmodule Ritmica.Catalog.StaffDescription do
  @moduledoc "Renders staff biographies using only the supported editor nodes and marks."
  import Phoenix.HTML, only: [html_escape: 1, safe_to_string: 1]

  @blocks %{
    "paragraph" => "p",
    "blockquote" => "blockquote",
    "bulletList" => "ul",
    "orderedList" => "ol",
    "listItem" => "li"
  }
  @marks %{"bold" => "strong", "italic" => "em", "strike" => "s", "underline" => "u"}

  def html("tiptap:" <> json) do
    case Jason.decode(json) do
      {:ok, %{"type" => "doc", "content" => content}} when is_list(content) ->
        IO.iodata_to_binary(Enum.map(content, &render/1))

      _ ->
        escape("tiptap:" <> json)
    end
  end

  def html(text), do: escape(text || "") |> String.replace("\n", "<br>")
  defp render(%{"type" => "hardBreak"}), do: "<br>"

  defp render(%{"type" => "text", "text" => text} = node) when is_binary(text) do
    Enum.reduce(List.wrap(node["marks"]), escape(text), &mark/2)
  end

  defp render(%{"type" => type} = node) do
    tag = if type == "heading", do: "h3", else: @blocks[type]
    children = if is_list(node["content"]), do: Enum.map(node["content"], &render/1), else: []
    wrap(tag, children)
  end

  defp render(_), do: ""

  defp mark(%{"type" => "link", "attrs" => %{"href" => url}}, text) when is_binary(url) do
    case URI.new(url) do
      {:ok, %URI{scheme: scheme, host: host}}
      when scheme in ["https", "http"] and is_binary(host) ->
        ["<a rel=\"nofollow noopener noreferrer\" href=\"", escape(url), "\">", text, "</a>"]

      _ ->
        text
    end
  end

  defp mark(%{"type" => type}, text), do: wrap(@marks[type], text)
  defp mark(_, text), do: text
  defp wrap(nil, children), do: children
  defp wrap(tag, children), do: ["<", tag, ">", children, "</", tag, ">"]
  defp escape(text), do: text |> html_escape() |> safe_to_string()
end
