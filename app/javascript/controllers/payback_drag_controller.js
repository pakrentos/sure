import { Controller } from "@hotwired/stimulus";

// Drag money that came in onto the purchase it was for: opens the dialog of the
// former with the latter chosen, so nothing is linked by a slip of the hand.
export default class extends Controller {
  static HINT = ["ring-2", "ring-inset", "ring-green-600", "rounded-lg"];

  connect() {
    this.listeners = {
      dragstart: this.#start,
      dragover: this.#over,
      dragleave: this.#leave,
      drop: this.#drop,
      dragend: this.#end,
    };
    for (const [name, listener] of Object.entries(this.listeners)) {
      this.element.addEventListener(name, listener);
    }
  }

  disconnect() {
    for (const [name, listener] of Object.entries(this.listeners)) {
      this.element.removeEventListener(name, listener);
    }
  }

  #start = (event) => {
    const row = this.#row(event);
    if (!row || row !== event.target) return;
    if (row.dataset.paybackKind !== "in") {
      event.preventDefault();
      return;
    }

    this.dragged = row.dataset.paybackId;
    event.dataTransfer.effectAllowed = "link";
    event.dataTransfer.setData("text/plain", this.dragged);
  };

  #over = (event) => {
    const row = this.#purchase(event);
    if (!row) return;

    event.preventDefault();
    event.dataTransfer.dropEffect = "link";
    if (row === this.hinted) return;
    this.#unhint();
    this.hinted = row;
    row.classList.add(...this.constructor.HINT);
  };

  #leave = (event) => {
    if (this.hinted && !this.hinted.contains(event.relatedTarget)) {
      this.#unhint();
    }
  };

  #drop = (event) => {
    const row = this.#purchase(event);
    if (!row) return;

    event.preventDefault();
    const query = new URLSearchParams({ purchase_id: row.dataset.paybackId });
    const modal = document.getElementById("modal");
    modal.removeAttribute("src");
    modal.src = `/transactions/${this.dragged}/payback/edit?${query}`;
    this.#end();
  };

  #end = () => {
    this.dragged = null;
    this.#unhint();
  };

  #unhint() {
    this.hinted?.classList.remove(...this.constructor.HINT);
    this.hinted = null;
  }

  #row(event) {
    return event.target.closest?.("[data-payback-id]");
  }

  #purchase(event) {
    const row = this.dragged && this.#row(event);
    return row?.dataset.paybackKind === "out" ? row : null;
  }
}
