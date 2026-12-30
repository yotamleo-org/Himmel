// The Run view without its shell, for a page that is not this bundle's own: the console loads it on the first click of an agent.
import "./zod-jitless";
import { createRoot } from "react-dom/client";
import { App } from "./App";
import { sourceFromLocation } from "./stream";
import css from "./styles.css" with { type: "text" };

const SHEET = css.replace(':root[data-theme="light"]{', ':host([data-theme="light"]){').replaceAll(":root{", ":host{")
  + ":host{display:block;color:var(--fg);font:var(--fs-sm)/1.55 var(--font-ui)}";

export function mount(el: HTMLElement, run: string, token: string): () => void {
  const shadow = el.attachShadow({ mode: "open" }), sheet = new CSSStyleSheet(), page = document.documentElement;
  sheet.replaceSync(SHEET);
  shadow.adoptedStyleSheets = [sheet];
  const follow = () => { el.dataset.theme = page.dataset.theme ?? "dark"; };
  follow();
  const theme = new MutationObserver(follow);
  theme.observe(page, { attributeFilter: ["data-theme"] });
  const root = createRoot(shadow);
  root.render(<App source={sourceFromLocation(`#${new URLSearchParams({ run, t: token })}`)} />);
  return () => { theme.disconnect(); root.unmount(); };
}
