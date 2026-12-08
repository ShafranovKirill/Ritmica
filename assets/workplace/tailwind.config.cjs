module.exports = {
  content: {
    relative: true,
    files: [
      "../../lib/ritmica_web/components/workplace_controls.ex",
      "../../deps/salad_ui/lib/salad_ui/{button,checkbox,input,label,table,textarea,helpers,card,badge,avatar}.ex",
    ],
  },
  corePlugins: { preflight: false },
  theme: {
    extend: {
      colors: {
        background: "var(--surface)",
        foreground: "var(--ink)",
        input: "var(--border)",
        ring: "var(--focus)",
        primary: { DEFAULT: "var(--primary)", foreground: "var(--on-primary)" },
        secondary: { DEFAULT: "var(--hover)", foreground: "var(--ink)" },
        accent: { DEFAULT: "var(--accent)", foreground: "var(--ink)" },
        muted: { DEFAULT: "var(--hover)", foreground: "var(--muted)" },
        destructive: { DEFAULT: "var(--danger-fill)", foreground: "var(--on-danger)" },
        card: { DEFAULT: "var(--surface)", foreground: "var(--ink)" },
      },
      borderRadius: { md: "var(--radius)" },
    },
  },
};
