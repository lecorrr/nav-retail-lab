"use strict";
{
  const all = (selector, inside = document) => [...inside.querySelectorAll(selector)];

  // Tabs. The panels that are not shown stay in the page, so that a search of the browser's finds them once opened.
  for (const list of all('[role="tablist"]')) {
    const tabs = all('[role="tab"]', list);
    const open = (chosen) => {
      for (const tab of tabs) {
        const isOpen = tab === chosen;
        tab.setAttribute("aria-selected", String(isOpen));
        tab.tabIndex = isOpen ? 0 : -1;
        document.getElementById(tab.getAttribute("aria-controls")).hidden = !isOpen;
      }
    };
    open(tabs[0]);
    list.addEventListener("click", (event) => {
      if (tabs.includes(event.target)) open(event.target);
    });
    list.addEventListener("keydown", (event) => {
      const step = { ArrowRight: 1, ArrowLeft: -1 }[event.key];
      if (!step) return;
      const next = tabs[(tabs.indexOf(document.activeElement) + step + tabs.length) % tabs.length];
      open(next);
      next.focus();
    });
  }

  // Sorting. Numbers are written as people read them: 1 234,5 with a real minus.
  const worth = (cell) => {
    const text = cell.dataset.v ?? cell.textContent.trim();
    const number = Number(text.replace(/[\s%+]/g, "").replace("\u2212", "-").replace(",", "."));
    return text === "" ? null : Number.isNaN(number) ? text : number;
  };
  const compare = (a, b) => {
    if (a === null || b === null) return (a === null) - (b === null);
    return typeof a === "number" && typeof b === "number" ? a - b : String(a).localeCompare(String(b), "uk");
  };
  for (const button of all("[data-sort]")) {
    button.addEventListener("click", () => {
      const heading = button.parentElement;
      const column = heading.cellIndex;
      const body = heading.closest("table").tBodies[0];
      const numbers = heading.classList.contains("n");
      const down = heading.ariaSort ? heading.ariaSort === "ascending" : numbers;
      for (const other of heading.parentElement.cells) other.removeAttribute("aria-sort");
      heading.setAttribute("aria-sort", down ? "descending" : "ascending");
      const rows = [...body.rows].map((row) => [worth(row.cells[column]), row]);
      // What has no value stays at the end in both directions.
      rows.sort(([a], [b]) => (a === null || b === null || !down ? compare(a, b) : compare(b, a)));
      body.append(...rows.map(([, row]) => row));
    });
  }

  // Searching.
  const filter = (input) => {
    const wanted = input.value.trim().toLocaleLowerCase("uk");
    const rows = all("tbody tr", document.getElementById(input.dataset.search));
    let shown = 0;
    for (const row of rows) {
      row.hidden = !row.textContent.toLocaleLowerCase("uk").includes(wanted);
      shown += !row.hidden;
    }
    const count = document.querySelector(`[data-count="${input.dataset.search}"]`);
    count.textContent = shown === rows.length ? "" : `Показано ${shown} з ${rows.length}`;
  };
  for (const input of all("[data-search]")) input.addEventListener("input", () => filter(input));

  for (const button of all("[data-print]")) button.addEventListener("click", () => print());
}
