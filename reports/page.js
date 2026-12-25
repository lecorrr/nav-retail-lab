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

  // Searching, and for the classes the cell of the matrix that was chosen.
  let chosen = "";
  const filter = (input) => {
    const wanted = input.value.trim().toLocaleLowerCase("uk");
    const rows = all("tbody tr", document.getElementById(input.dataset.search));
    let shown = 0;
    for (const row of rows) {
      const isClass = !row.dataset.class || !chosen || row.dataset.class === chosen;
      row.hidden = !(isClass && row.textContent.toLocaleLowerCase("uk").includes(wanted));
      shown += !row.hidden;
    }
    const count = document.querySelector(`[data-count="${input.dataset.search}"]`);
    count.textContent = shown === rows.length ? "" : `Показано ${shown} з ${rows.length}`;
  };
  for (const input of all("[data-search]")) input.addEventListener("input", () => filter(input));
  const buttons = all("button[data-class]");
  for (const button of buttons) {
    button.addEventListener("click", () => {
      chosen = button.dataset.class === chosen ? "" : button.dataset.class;
      for (const other of buttons) {
        if (other.dataset.class) other.setAttribute("aria-pressed", String(other.dataset.class === chosen));
        else other.hidden = !chosen;
      }
      filter(document.querySelector('[data-search="class-items"]'));
    });
  }

  // What a bar is made of, under the pointer or for whoever comes by with the keyboard.
  const tip = document.querySelector(".tip");
  const show = (target, x, y) => {
    tip.textContent = target.dataset.tip;
    tip.hidden = false;
    tip.style.left = `${Math.min(x + 14, innerWidth - tip.offsetWidth - 8)}px`;
    tip.style.top = `${Math.min(y + 14, innerHeight - tip.offsetHeight - 8)}px`;
  };
  for (const target of all("[data-tip]")) {
    target.addEventListener("pointermove", (event) => show(target, event.clientX, event.clientY));
    target.addEventListener("focus", () => {
      const { left, bottom } = target.getBoundingClientRect();
      show(target, left, bottom);
    });
    for (const end of ["pointerleave", "blur"]) target.addEventListener(end, () => (tip.hidden = true));
  }

  for (const button of all("[data-print]")) button.addEventListener("click", () => print());
}
