// Draws the lines between the steps of example.html, and switches between dark and light.
const steps = document.querySelector(".steps"), svg = steps.querySelector("svg"), say = steps.querySelector(".say");
const head = (id, color) => `<marker id="${id}" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="11" markerHeight="11" markerUnits="userSpaceOnUse" orient="auto"><path d="M0 0L10 5L0 10z" style="fill:var(${color});stroke:none"/></marker>`;

function draw() {
  const o = steps.getBoundingClientRect();
  const at = (e) => { const r = e.getBoundingClientRect(); return { l: r.left - o.left, r: r.right - o.left, t: r.top - o.top, b: r.bottom - o.top, x: (r.left + r.right) / 2 - o.left }; };
  const line = (d, kind = "", tip = "way") => `<path class="${kind}" d="${d}" marker-end="url(#${tip})"/>`;
  const row = [...steps.querySelectorAll(".bx:not(.some)")].map(at), some = at(steps.querySelector(".bx.some"));
  const [first, red, build, green] = row, y = red.t - 30;
  svg.innerHTML = `<defs>${head("way", "--rule-strong")}${head("again", "--accent")}</defs>`
    + row.slice(1).map((b, n) => line(`M${row[n].r},${b.t + 32}H${b.l - 2}`)).join("")
    + line(`M${first.x},${first.b}V${some.t - 2}`, "some") + line(`M${build.x},${some.t}V${build.b + 2}`, "some")
    + line(`M${red.x},${red.t}V${y + 10}Q${red.x},${y} ${red.x + 10},${y}H${green.x - 10}Q${green.x},${y} ${green.x},${y + 10}V${green.t - 2}`, "same", "again");
  say.style.left = `${(red.x + green.x - say.offsetWidth) / 2}px`;
  say.style.top = `${y - 12}px`;
}
document.querySelector(".theme").addEventListener("click", (e) => {
  const root = document.documentElement, light = root.dataset.theme !== "light";
  root.dataset.theme = light ? "light" : "dark";
  e.target.textContent = light ? "Dark theme" : "Light theme";
});
addEventListener("resize", draw);
document.fonts.ready.then(draw);
