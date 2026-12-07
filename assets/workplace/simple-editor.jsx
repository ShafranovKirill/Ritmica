/*
 * Field-sized adaptation of Tiptap's MIT-licensed Simple Editor template.
 * https://github.com/ueberdosis/tiptap-ui-components/tree/799929bea4804c73767562b69f8acc2acdb8ac86/apps/web/src/components/tiptap-templates/simple
 * The template controls used here and their license are in ./tiptap-ui.
 */
import React, { useState } from "react";
import { EditorContent, EditorContext, useEditor } from "@tiptap/react";
import StarterKit from "@tiptap/starter-kit";
import { Toolbar, ToolbarGroup, ToolbarSeparator } from "./tiptap-ui/components/tiptap-ui-primitive/toolbar";
import { UndoRedoButton } from "./tiptap-ui/components/tiptap-ui/undo-redo-button";
import { HeadingButton } from "./tiptap-ui/components/tiptap-ui/heading-button";
import { ListButton } from "./tiptap-ui/components/tiptap-ui/list-button";
import { BlockquoteButton } from "./tiptap-ui/components/tiptap-ui/blockquote-button";
import { MarkButton } from "./tiptap-ui/components/tiptap-ui/mark-button";
import { LinkButton, LinkContent } from "./tiptap-ui/components/tiptap-ui/link-popover";

export function SimpleEditor({ content, onUpdate, label, toolbarLabel }) {
  const [linkOpen, setLinkOpen] = useState(false);
  const editor = useEditor({
    content,
    shouldRerenderOnTransaction: false,
    extensions: [StarterKit.configure({
      heading: { levels: [3] },
      code: false,
      codeBlock: false,
      horizontalRule: false,
      link: {
        openOnClick: false,
        defaultProtocol: "https",
        isAllowedUri: href => /^https?:\/\/[^\s]+$/i.test(href),
      },
    })],
    editorProps: { attributes: { role: "textbox", "aria-multiline": "true", "aria-label": label } },
    onUpdate: ({ editor }) => onUpdate(editor.isEmpty ? "" : "tiptap:" + JSON.stringify(editor.getJSON())),
  });
  const control = (ru, en) => {
    const name = document.documentElement.lang === "en" ? en : ru;
    return { "aria-label": name, tooltip: name, tabIndex: 0 };
  };

  return (
    <EditorContext.Provider value={{ editor }}>
      <Toolbar aria-label={toolbarLabel}>
        <ToolbarGroup>
          <UndoRedoButton action="undo" {...control("Отменить ввод", "Undo")} />
          <UndoRedoButton action="redo" {...control("Повторить ввод", "Redo")} />
        </ToolbarGroup>
        <ToolbarSeparator />
        <ToolbarGroup>
          <HeadingButton level={3} {...control("Заголовок", "Heading")} />
          <ListButton type="bulletList" {...control("Список", "Bullet list")} />
          <ListButton type="orderedList" {...control("Нумерованный список", "Numbered list")} />
          <BlockquoteButton {...control("Цитата", "Blockquote")} />
        </ToolbarGroup>
        <ToolbarSeparator />
        <ToolbarGroup>
          <MarkButton type="bold" {...control("Жирный", "Bold")} />
          <MarkButton type="italic" {...control("Курсив", "Italic")} />
          <MarkButton type="underline" {...control("Подчёркнутый", "Underline")} />
          <MarkButton type="strike" {...control("Зачёркнутый", "Strikethrough")} />
          <LinkButton {...control("Ссылка", "Link")} aria-expanded={linkOpen} onClick={() => setLinkOpen(!linkOpen)} />
        </ToolbarGroup>
      </Toolbar>
      {linkOpen && <LinkContent editor={editor} onDone={() => setLinkOpen(false)} />}
      <EditorContent editor={editor} />
    </EditorContext.Provider>
  );
}
