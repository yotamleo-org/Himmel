// The Breakdown view, and the filter bar and ticket row that every view shares.
/**
 * Every view is (model, ui, go) -> Node. ui is one flat object: view, q, step, t and the filters.
 * go(patch) merges the patch into ui and draws the page again; go({ t: key }) opens a ticket.
 */
const make = (tag, cls, text) => {
  const el = document.createElement(tag);
  if (cls) el.className = cls;
  if (text != null) el.textContent = text;
  return el;
};

export function match(ticket, ui) {
  const q = (ui.q ?? "").trim().toLowerCase();
  return (!q || `${ticket.key} ${ticket.title}`.toLowerCase().includes(q)) && (!ui.step || ticket.step === ui.step);
}

export function filters(model, ui, go) {
  const bar = make("div", "w21-filters"), find = make("input"), step = make("select");
  find.type = "search";
  find.value = ui.q ?? "";
  find.setAttribute("aria-label", "Find a ticket");
  find.onchange = () => go({ q: find.value });
  step.setAttribute("aria-label", "Step");
  for (const [id, label] of [["", "Any step"], ...model.stages.flatMap((s) => s.steps).filter((s) => s.live).map((s) => [s.id, s.label])]) {
    const option = make("option", "", label);
    option.value = id;
    step.append(option);
  }
  step.value = ui.step ?? "";
  step.onchange = () => go({ step: step.value });
  bar.append(find, step);
  return bar;
}

export function ticketRow(ticket, opts, go) {
  const row = make("div", "w21-tk"), name = make("button", "w21-nm", ticket.title);
  row.dataset.ticket = ticket.key;
  name.type = "button";
  name.onclick = () => go({ t: ticket.key });
  row.append(make("span", "w21-key", ticket.key), name, make("span", "w21-stp", opts?.label ?? ticket.step));
  return row;
}

export function breakdown(_model, _ui, _go) {
  return make("div", "w21-breakdown");
}
